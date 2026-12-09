# Checks that an APK is signed with the expected key (so phones accept it as an update).
# Usage: python3 apkcert.py app.apk <sha256 of the signing certificate>
import sys, struct, hashlib
def certs(path):
    d = open(path, 'rb').read()
    e = d.rfind(b'PK\x05\x06'); cd = struct.unpack('<I', d[e+16:e+20])[0]
    if d[cd-16:cd] != b'APK Sig Block 42':
        return []
    sz = struct.unpack('<Q', d[cd-24:cd-16])[0]; p = cd - sz - 8 + 8; end = cd - 24; out = []
    def lp(b, o):
        n = struct.unpack('<I', b[o:o+4])[0]; return b[o+4:o+4+n], o+4+n
    while p < end:
        n = struct.unpack('<Q', d[p:p+8])[0]; i = struct.unpack('<I', d[p+8:p+12])[0]; v = d[p+12:p+8+n]; p += 8 + n
        if i in (0x7109871a, 0xf05368c0):
            signers, _ = lp(v, 0); o = 0
            while o < len(signers):
                s, o = lp(signers, o); sd, _ = lp(s, 0); _, q = lp(sd, 0); cs, _ = lp(sd, q); k = 0
                while k < len(cs):
                    c, k = lp(cs, k); out.append(hashlib.sha256(c).hexdigest())
    return out
apk, want = sys.argv[1], sys.argv[2].lower()
got = set(certs(apk))
print(apk, 'signed by', got)
if want not in got:
    print('::error::This APK is NOT signed with the usual key. Phones would refuse it as an update. Check the SIGNING_BUNDLE secret.')
    sys.exit(1)
print('Signing key OK')
