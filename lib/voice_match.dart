/// Finds the product an outlet said or typed, in Hindi or English:
/// "एक बॉक्स मेयोनीज़", "do box mayonnaise", "टोर्टिला दो बॉक्स".
/// Hindi words are turned into Latin letters and both sides are compared by their
/// "sound skeleton" (consonants, similar sounds counted as near), so small spelling
/// differences from the phone's voice typing still match.
library;

const _cons = {
  'क': 'k', 'ख': 'kh', 'ग': 'g', 'घ': 'gh', 'ङ': 'n', 'च': 'ch', 'छ': 'chh', 'ज': 'j', 'झ': 'jh', 'ञ': 'n',
  'ट': 't', 'ठ': 'th', 'ड': 'd', 'ढ': 'dh', 'ण': 'n', 'त': 't', 'थ': 'th', 'द': 'd', 'ध': 'dh', 'न': 'n',
  'प': 'p', 'फ': 'ph', 'ब': 'b', 'भ': 'bh', 'म': 'm', 'य': 'y', 'र': 'r', 'ल': 'l', 'व': 'v', 'श': 'sh',
  'ष': 'sh', 'स': 's', 'ह': 'h', 'क़': 'q', 'ख़': 'kh', 'ग़': 'g', 'ज़': 'z', 'ड़': 'r', 'ढ़': 'rh', 'फ़': 'f',
};
const _nukta = {'ज': 'z', 'फ': 'f', 'ड': 'r', 'ढ': 'rh', 'क': 'q', 'ख': 'kh', 'ग': 'g'};
const _vowels = {
  'अ': 'a', 'आ': 'aa', 'इ': 'i', 'ई': 'ee', 'उ': 'u', 'ऊ': 'oo', 'ए': 'e', 'ऐ': 'ai', 'ओ': 'o', 'औ': 'au',
  'ऋ': 'ri', 'ऑ': 'o', 'ऍ': 'e',
};
const _matras = {
  'ा': 'aa', 'ि': 'i', 'ी': 'ee', 'ु': 'u', 'ू': 'oo', 'े': 'e', 'ै': 'ai', 'ो': 'o', 'ौ': 'au', 'ॉ': 'o',
  'ृ': 'ri', 'ॅ': 'e',
};
const _digits = {'०': '0', '१': '1', '२': '2', '३': '3', '४': '4', '५': '5', '६': '6', '७': '7', '८': '8', '९': '9'};

/// Devanagari -> Latin letters (rough, good enough for matching)
String roman(String s) {
  final ch = s.split('');
  final out = StringBuffer();
  var i = 0;
  while (i < ch.length) {
    final c = ch[i];
    if (_cons.containsKey(c)) {
      var cons = _cons[c]!;
      if (i + 1 < ch.length && ch[i + 1] == '़') {
        cons = _nukta[c] ?? cons;
        i++;
      }
      final next = i + 1 < ch.length ? ch[i + 1] : '';
      if (_matras.containsKey(next)) {
        out.write(cons + _matras[next]!);
        i += 2;
        continue;
      }
      if (next == '्') {
        out.write(cons);
        i += 2;
        continue;
      }
      out.write('${cons}a');
      i++;
      continue;
    }
    if (_vowels.containsKey(c)) {
      out.write(_vowels[c]);
    } else if (c == 'ं' || c == 'ँ') {
      out.write('n');
    } else if (c == 'ः') {
      out.write('h');
    } else if (_digits.containsKey(c)) {
      out.write(_digits[c]);
    } else if (c != '़' && c != '्') {
      out.write(c);
    }
    i++;
  }
  return out.toString();
}

/// "मेयोनीज़" and "mayonnaise" both -> "mns"
String skeleton(String word) {
  var w = roman(word.toLowerCase()).replaceAll(RegExp(r'[^a-z0-9]'), '');
  if (w.isEmpty) return '';
  w = w.replaceAll('tch', 'ch').replaceAllMapped(RegExp(r'c(?=[eiy])'), (_) => 's');
  for (final p in const [
    ['chh', 'c'], ['ch', 'c'], ['ph', 'f'], ['sh', 's'], ['th', 't'], ['dh', 'd'], ['kh', 'k'], ['gh', 'g'],
    ['bh', 'b'], ['jh', 'j'], ['ck', 'k'], ['q', 'k'], ['c', 'k'], ['x', 'ks'], ['z', 's'], ['w', 'v'],
  ]) {
    w = w.replaceAll(p[0], p[1]);
  }
  final s = w[0] + w.substring(1).replaceAll(RegExp(r'[aeiouy]'), '');
  return s.replaceAllMapped(RegExp(r'(.)\1+'), (m) => m[1]!);
}

const _near = {'js', 'sj', 'vb', 'bv', 'td', 'dt', 'kg', 'gk', 'pb', 'bp', 'fp', 'pf', 'rd', 'dr', 'nm', 'mn'};

double _lev(String a, String b) {
  final d = List<double>.generate(b.length + 1, (j) => j.toDouble());
  for (var i = 1; i <= a.length; i++) {
    var p = d[0];
    d[0] = i.toDouble();
    for (var j = 1; j <= b.length; j++) {
      final x = a[i - 1], y = b[j - 1];
      final cost = x == y ? 0.0 : (_near.contains('$x$y') ? .35 : 1.0);
      final t = d[j];
      final v = [d[j] + 1, d[j - 1] + 1, p + cost];
      d[j] = v.reduce((m, e) => e < m ? e : m);
      p = t;
    }
  }
  return d[b.length];
}

/// 0..1, how alike two skeletons sound
double soundAlike(String a, String b) {
  if (a.isEmpty || b.isEmpty) return 0;
  if (a.length <= 2 || b.length <= 2) return _lev(a, b) <= .35 ? 1 : 0;
  final m = a.length > b.length ? a.length : b.length;
  return 1 - _lev(a, b) / m;
}

/// words of a name, without numbers like "12" or "8gm"
List<String> words(String s) => s
    .toLowerCase()
    .split(RegExp(r'[\s(),.\-/]+'))
    .where((t) => t.isNotEmpty && !RegExp(r'^[\d.०-९]+[a-z]*$').hasMatch(t))
    .toList();

/// How well the spoken words fit one product (0 = not at all).
double matchScore(List<String> spokenSkeletons, Set<String> productSkeletons) {
  if (productSkeletons.isEmpty) return 0;
  double sc = 0;
  var hit = 0;
  for (final s in spokenSkeletons) {
    double best = 0;
    for (final p in productSkeletons) {
      final v = soundAlike(s, p);
      if (v > best) best = v;
    }
    if (best >= .66) {
      sc += best;
      hit++;
    }
  }
  if (sc > 0) sc += .1 * hit / productSkeletons.length; // prefer the product whose words were all said
  return sc;
}
