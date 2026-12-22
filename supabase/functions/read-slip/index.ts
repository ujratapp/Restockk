// =====================================================================
// Restockk · read-slip  (owner only)
// Reads a local supplier's slip / kachcha bill photo with Google Gemini and returns:
//   - whether the photo is usable (and why not: blurry, cut off, ...)
//   - supplier, slip no, date, item lines (name, qty, unit, rate, amount), totals
// Same reader as DayClose's "read-bill". Only the Restockk OWNER login can call it.
//
// Secrets needed (Supabase → Edge Functions → Secrets):
//   GEMINI_API_KEY   – from https://aistudio.google.com/apikey
//   GEMINI_MODEL     – optional, default "gemini-flash-lite-latest"
// Handwriting logic (Dec 2026): on kirana slips the one price on a line is the LINE AMOUNT and
// "100gm" / "10 kg" is the pack size, so "Haldi 100gm 32" = ₹32, not 100 × 32. See finish().
// =====================================================================
import { createClient } from 'npm:@supabase/supabase-js@2';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

const PROMPT = `You read bills, invoices, challans and kachcha (handwritten) slips from Indian shops and local suppliers (kirana stores, egg, milk and paneer sellers).
Text may be English, Hindi or Marathi, printed or handwritten. Amounts are in Indian Rupees.

STEP 1 – Judge the photo. Set "usable" to false if ANY of these is true, and set "problem":
  "not_a_bill"  – the photo is not a bill/receipt/invoice
  "blurry"      – text is too blurred or shaky to read amounts reliably
  "dark"        – too dark or too much glare to read
  "cut_off"     – part of the bill (item lines or the total) is outside the photo
  "too_far"     – bill is too small in the photo to read
  "other"       – anything else that stops a reliable reading (explain in "problem_detail")
If the photo is readable, "usable" = true and "problem" = "none".

STEP 2 – If usable, read the bill exactly. Do NOT guess numbers you cannot see; use null.
  party_name: the seller/supplier name at the top (not the buyer)
  bill_no, bill_date (YYYY-MM-DD if a date is visible, else "")
  items: every item line with name (as written, translated to simple English if in Hindi/Marathi, keep brand),
         qty (number), unit (kg, g, pcs, dozen, ltr, box, pkt … or ""), rate (price per unit), amount (line total)
  subtotal, tax (total GST/tax), discount, total (the final amount payable)
  confidence: "high" if every number was clearly readable, "medium" if a few were hard, "low" otherwise
  notes: short remark if something looked odd (overwriting, corrections, missing total), else "".`;

const SCHEMA = {
  type: 'OBJECT',
  properties: {
    usable: { type: 'BOOLEAN' },
    problem: { type: 'STRING', enum: ['none', 'not_a_bill', 'blurry', 'dark', 'cut_off', 'too_far', 'other'] },
    problem_detail: { type: 'STRING' },
    party_name: { type: 'STRING' },
    bill_no: { type: 'STRING' },
    bill_date: { type: 'STRING' },
    items: {
      type: 'ARRAY',
      items: {
        type: 'OBJECT',
        properties: {
          name: { type: 'STRING' },
          qty: { type: 'NUMBER', nullable: true },
          unit: { type: 'STRING' },
          rate: { type: 'NUMBER', nullable: true },
          amount: { type: 'NUMBER', nullable: true },
        },
        required: ['name'],
      },
    },
    subtotal: { type: 'NUMBER', nullable: true },
    tax: { type: 'NUMBER', nullable: true },
    discount: { type: 'NUMBER', nullable: true },
    total: { type: 'NUMBER', nullable: true },
    confidence: { type: 'STRING', enum: ['high', 'medium', 'low'] },
    notes: { type: 'STRING' },
  },
  required: ['usable', 'problem', 'items', 'confidence'],
};

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);
  try {
    // 1. Who is calling?
    const token = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
    if (!token) return json({ error: 'Please log in again' }, 401);
    // Works with old (anon) and new (publishable) Supabase keys: falls back to the key the app sent
    const apiKey = Deno.env.get('SUPABASE_ANON_KEY') || Deno.env.get('SUPABASE_PUBLISHABLE_KEY') || req.headers.get('apikey') || '';
    const sb = createClient(Deno.env.get('SUPABASE_URL')!, apiKey, {
      global: { headers: { Authorization: `Bearer ${token}` } },
      auth: { persistSession: false },
    });
    const { data: { user } } = await sb.auth.getUser(token);
    if (!user) return json({ error: 'Please log in again' }, 401);
    const { data: owner } = await sb.rpc('is_owner');
    if (owner !== true) return json({ error: 'Owner only' }, 403);

    // 2. The photo
    // One photo ({image}) or several pages of the same bill ({images: [{image, mime}, ...]})
    const body = await req.json();
    const pages: { image: string; mime?: string }[] = Array.isArray(body.images) && body.images.length
      ? body.images : (body.image ? [{ image: body.image, mime: body.mime }] : []);
    if (!pages.length || pages.some((p) => !p?.image || typeof p.image !== 'string')) return json({ error: 'No photo received' }, 400);
    if (pages.length > 8) return json({ error: 'At most 8 pages per bill' }, 413);
    if (pages.reduce((a, p) => a + p.image.length, 0) > 12_000_000) return json({ error: 'Photos too large' }, 413);

    // 3. Read the slip (with this project's Google key, or through DayClose's reader).
    //    If the item lines don't add up to the slip total even after the handwriting logic below,
    //    read it once more (the reader often misreads a digit the first time) and keep the better reading.
    const started = Date.now();
    let first = await readOnce(pages);
    if ('error' in first) return json({ error: first.error }, first.status);
    let best = finish(first.bill, first.model);
    if (best.adds_up === false && best.usable !== false && Date.now() - started < 55_000) {
      const again = await readOnce(pages);
      if (!('error' in again)) {
        const b2 = finish(again.bill, again.model);
        const gap = (b: Bill) => b.total == null ? Infinity : Math.abs(Number(b.total) - b.items_total);
        if (b2.adds_up === true || gap(b2) < gap(best)) best = b2;
      }
      best.reread = true;
    }
    return json(best);
  } catch (e) {
    return json({ error: String((e as Error)?.message || e) }, 500);
  }
});


// ===================== reading =====================
type Bill = Record<string, any>;
type ReadResult = { bill: Bill; model: string } | { error: string; status: number };

async function readOnce(pages: { image: string; mime?: string }[]): Promise<ReadResult> {
  const key = Deno.env.get('GEMINI_API_KEY');
  if (!key) {
    // No Google key here: let DayClose's reader (same engine, its own key) read it.
    // Link (url + shared key) is in the private app_secrets table (service role only).
    const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
    const { data: rows } = await admin.from('app_secrets').select('key, value').in('key', ['dayclose_reader_url', 'dayclose_reader_key']);
    const cfg = Object.fromEntries((rows || []).map((r: { key: string; value: string }) => [r.key, r.value]));
    if (!cfg.dayclose_reader_url || !cfg.dayclose_reader_key) return { error: 'Slip reader not set up yet', status: 500 };
    const r = await fetch(cfg.dayclose_reader_url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'x-relay-key': cfg.dayclose_reader_key },
      body: JSON.stringify({ images: pages, prompt_hint: 'local supplier slip', prompt_extra: HANDWRITING }),
    });
    const j = await r.json().catch(() => null);
    if (!r.ok || !j || j.error) return { error: j?.error || `Slip reader error ${r.status}`, status: r.status >= 400 ? r.status : 502 };
    return { bill: j, model: j.model || 'dayclose-reader' };
  }
  const model = Deno.env.get('GEMINI_MODEL') || 'gemini-flash-lite-latest';
  // Ask Gemini (retry when busy, then other Flash models)
  const models = [...new Set([model, 'gemini-flash-latest', 'gemini-2.5-flash', 'gemini-2.5-flash-lite'])];
  const reqBody = JSON.stringify({
    contents: [{ role: 'user', parts: [
      ...pages.map((p) => ({ inline_data: { mime_type: p.mime || 'image/jpeg', data: p.image } })),
      { text: (pages.length > 1
        ? `These ${pages.length} photos are the pages of ONE bill, in order (page 1 first). Read all pages together as one bill: list the item lines from every page once (do not repeat lines that appear on two photos), and take the totals from the page that has them — usually the last page. Judge "usable" for the set: only false if a page needed for items or the total cannot be read.\n\n${PROMPT}`
        : PROMPT) + '\n\n' + HANDWRITING },
    ] }],
    generationConfig: { response_mime_type: 'application/json', response_schema: SCHEMA },
  });
  const started = Date.now();
  const busy = (status: number, msg: string) => status === 429 || status === 500 || status === 503 || status === 504 || /overload|high demand|unavailable|try again later|resource exhausted/i.test(msg);
  let g: any = null, usedModel = model, lastErr = '';
  attempts: for (const m of models) {
    for (let tryNo = 0; tryNo < 2; tryNo++) {
      const left = 60_000 - (Date.now() - started);
      if (left < 10_000) break attempts;
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), Math.min(45_000, left));
      let r: Response;
      try {
        r = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${m}:generateContent`, {
          signal: ctrl.signal, method: 'POST', headers: { 'Content-Type': 'application/json', 'x-goog-api-key': key }, body: reqBody,
        });
      } catch (e) {
        clearTimeout(timer);
        lastErr = (e as Error)?.name === 'AbortError' ? 'Bill reader took too long' : String((e as Error)?.message || e);
        continue;
      }
      clearTimeout(timer);
      const j = await r.json().catch(() => ({}));
      if (r.ok) { g = j; usedModel = m; break attempts; }
      lastErr = j?.error?.message || `Gemini error ${r.status}`;
      if (r.status === 404 || /not found|not supported/i.test(lastErr)) continue attempts;
      if (!busy(r.status, lastErr)) return { error: lastErr, status: 502 };
      await new Promise((res) => setTimeout(res, tryNo === 0 ? 2500 : 5000));
    }
  }
  if (!g) return { error: 'Bill reader is busy right now (Google). Wait a minute and try again. (' + lastErr.slice(0, 120) + ')', status: 503 };
  const text = g?.candidates?.[0]?.content?.parts?.map((p: { text?: string }) => p.text || '').join('') || '';
  try { return { bill: JSON.parse(text), model: usedModel }; } catch { return { error: 'Could not read the slip, please retake', status: 502 }; }
}

const HANDWRITING = `HANDWRITTEN KIRANA SLIPS: shopkeepers usually write ONE price per line and that price is the LINE AMOUNT, e.g.
"हल्दी 100gm 32" = Haldi, pack of 100 g, amount 32 (NOT 100 × 32);  "आटा 10 kg 350" = Aata 10 kg bag, amount 350;
"धनिया 100 26" = Dhaniya 100 g, amount 26;  "बर्तन बार (2) 20" = 2 pcs, amount 20.
For such lines put the number in "amount", put the weight/size in qty + unit, and leave "rate" null.
Only fill "rate" when the slip really shows a per-unit price (e.g. "30 × 185 = 5550", "2 kg @ 50").
Finally add up your line amounts and compare with the written total; if they differ, look again at the digits that are easy to confuse in handwriting (1/7, 4/9, 5/6, 0/6, 3/8, 2/7) and at lines you may have missed or read twice.`;

// ===================== handwriting logic =====================
// Weight / volume units: the number before them is a pack size on kirana slips, not a count.
function unitInfo(u: unknown): { u: string; f: number; size: boolean } {
  const s = String(u ?? '').trim().toLowerCase().replace(/\./g, '');
  if (/^(g|gm|gms|gram|grams|gr|grm|ग्राम|ग्रा|ग्रा०)$/.test(s)) return { u: 'g', f: 0.001, size: true };
  if (/^(kg|kgs|kilo|kilogram|किलो|कि०|किग्रा)$/.test(s)) return { u: 'kg', f: 1, size: true };
  if (/^(ml|मिली)$/.test(s)) return { u: 'ml', f: 0.001, size: true };
  if (/^(l|lt|ltr|ltrs|litre|liter|lit|लीटर|ली)$/.test(s)) return { u: 'ltr', f: 1, size: true };
  return { u: String(u ?? '').trim(), f: 1, size: false };
}
const r2 = (x: number) => Math.round(x * 100) / 100;
const close = (a: number, b: number) => Math.abs(a - b) <= Math.max(1, Math.abs(b) * 0.01);
const numOrNull = (v: unknown) => (v == null || v === '' || !isFinite(Number(v)) ? null : Number(v));

type Opt = { amount: number; kind: 'keep' | 'pack' | 'perkg' };

/** One price written against a pack size → that price is the line amount. */
function asPack(it: Bill, amount: number) {
  const ui = unitInfo(it.unit);
  const size = `${Number(it.qty)} ${ui.u}`.trim();
  const name = String(it.name || '').trim();
  const has = name.replace(/\s/g, '').toLowerCase().includes(String(Number(it.qty)) + ui.u.toLowerCase().slice(0, 1));
  it.name = has || !ui.u ? name : `${name} ${size}`;
  it.qty = 1; it.unit = 'pkt'; it.rate = r2(amount); it.amount = r2(amount);
}

function finish(raw: Bill, model: string): Bill {
  const bill: Bill = { ...raw };
  if (bill.problem === 'none') bill.problem = '';
  const items: Bill[] = (Array.isArray(bill.items) ? bill.items : []).filter((i: Bill) => i && i.name).map((i: Bill) => ({ ...i }));
  const fixes: string[] = [];

  // For each line, list the possible readings (first = most likely for a handwritten slip)
  const choices: Opt[][] = items.map((it) => {
    const q = numOrNull(it.qty), r = numOrNull(it.rate), a = numOrNull(it.amount);
    const ui = unitInfo(it.unit);
    if (ui.size) it.unit = ui.u;
    if (q == null || r == null) {
      if (a == null && r != null) return [{ amount: r, kind: 'pack' }]; // a lone price = line amount
      return [];
    }
    // amount missing, or it is just qty × price (maybe the reader multiplied a pack size by the line amount)
    if (a == null || (close(q * r, a) && q !== 1)) {
      const opts: Opt[] = [];
      if (ui.size) opts.push({ amount: r, kind: 'pack' });
      opts.push({ amount: q * r, kind: 'keep' });
      if (ui.f !== 1) opts.push({ amount: q * ui.f * r, kind: 'perkg' });
      if (!ui.size) opts.push({ amount: r, kind: 'pack' });
      return opts;
    }
    if (close(q * ui.f * r, a)) return []; // e.g. 200 g × ₹260/kg = ₹52 – correct
    if (close(r, a)) return ui.size || q > 1 ? [{ amount: a, kind: 'pack' }] : [];
    return [];
  });

  // Use the written total to decide between readings when the first guess doesn't add up
  const fixedSum = items.reduce((s, it, k) => s + (choices[k].length ? 0 : Number(it.amount) || 0), 0);
  const amb = choices.map((c, k) => [c, k] as const).filter(([c]) => c.length > 0);
  const pick = amb.map(() => 0);
  const target = numOrNull(bill.subtotal) ?? (numOrNull(bill.total) != null ? Number(bill.total) - (Number(bill.tax) || 0) + (Number(bill.discount) || 0) : null);
  const sumOf = (p: number[]) => fixedSum + amb.reduce((s, [c], i) => s + c[p[i]].amount, 0);
  if (target != null && amb.length && !close(sumOf(pick), target)) {
    let combos = amb.reduce((n, [c]) => n * c.length, 1);
    if (combos <= 50_000) {
      let bestP: number[] | null = null, bestChanges = Infinity;
      const p = amb.map(() => 0);
      for (let n = 0; n < combos; n++) {
        let x = n;
        for (let i = 0; i < amb.length; i++) { p[i] = x % amb[i][0].length; x = Math.floor(x / amb[i][0].length); }
        if (close(sumOf(p), target)) {
          const ch = p.filter((v) => v !== 0).length;
          if (ch < bestChanges) { bestChanges = ch; bestP = [...p]; }
        }
      }
      if (bestP) bestP.forEach((v, i) => (pick[i] = v));
    }
  }
  amb.forEach(([c, k], i) => {
    const o = c[pick[i]], it = items[k];
    if (o.kind === 'pack') { asPack(it, o.amount); fixes.push(`${it.name}: ${r2(o.amount)}`); }
    else it.amount = r2(o.amount);
  });

  const itemsTotal = r2(items.reduce((a, i) => a + (Number(i.amount) || 0), 0));
  const missing = items.filter((i) => numOrNull(i.amount) == null).length;
  let addsUp: boolean | null = null;
  if (target != null && items.length) addsUp = missing ? false : Math.abs(itemsTotal - target) <= Math.max(2, Math.abs(target) * 0.01);
  if (bill.subtotal != null && bill.total != null) {
    const want = Number(bill.subtotal) + (Number(bill.tax) || 0) - (Number(bill.discount) || 0);
    if (Math.abs(want - Number(bill.total)) > Math.max(2, Math.abs(Number(bill.total)) * 0.01)) addsUp = false;
  }
  if (bill.usable && !items.length && bill.total == null) { bill.usable = false; bill.problem = bill.problem || 'other'; bill.problem_detail = bill.problem_detail || 'No items or total found'; }
  if (fixes.length) bill.notes = [bill.notes, `Read as pack price: ${fixes.join(', ')}`].filter(Boolean).join(' · ');
  if (missing) bill.notes = [bill.notes, `${missing} line${missing > 1 ? 's' : ''} without an amount`].filter(Boolean).join(' · ');
  return { ...bill, items, items_total: itemsTotal, adds_up: addsUp, model };
}
