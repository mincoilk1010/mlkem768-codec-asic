#!/usr/bin/env python3
"""Golden model + bộ sinh vector cho mlkem_compress_enc (ML-KEM-768, FIPS 203).

Chạy:  python3 gen_vectors.py [thư_mục_ra]      (mặc định: ./vec)

Tạo trong thư mục ra:
  tb_coef.hex   mọi hệ số x của mọi đa thức nối nhau, 1 hệ số 12 bit/dòng (3 chữ số hex)
  tb_dsel.hex   1 dòng/đa thức: 0 -> d=1, 1 -> d=4, 2 -> d=10
  tb_word.hex   mọi từ 32 bit mong đợi nối nhau, 1 từ/dòng (8 chữ số hex)
  tb_dec.hex    hệ số mong đợi ở đầu ra đường giải nén: Decompress(ByteDecode(từ)), 1 hệ số/dòng
  tb_exact.hex  1 dòng/đa thức: 1 nếu loopback phải trả về đúng hệ số đầu vào (x = Decompress(y)), 0 nếu không
  tb_params.vh  localparam NPOLY / NCOEF / NWORDS cho testbench
  vectors/poly_d<d>_<idx>.coef.hex / .word.hex   định dạng theo interface_chung mục 6
"""
import math
import os
import random
import sys
from fractions import Fraction

Q = 3329
D_OF_SEL = {0: 1, 1: 4, 2: 10}
SEL_OF_D = {1: 0, 4: 1, 10: 2}


# ----------------------------------------------------------------------------
# Compress / Decompress (FIPS 203 §4.2.1, công thức 4.7 và 4.8)
# ----------------------------------------------------------------------------
def compress(x: int, d: int) -> int:
    assert 0 <= x < Q and d in (1, 4, 10)
    return ((x << (d + 1)) + Q) // (2 * Q) % (1 << d)


def decompress(y: int, d: int) -> int:
    assert 0 <= y < (1 << d)
    return ((Q * y) + (1 << (d - 1))) >> d


def selfcheck_compress():
    for d in (1, 4, 10):
        for x in range(Q):
            v = Fraction((1 << d) * x, Q)                  # 2^d * x / q chính xác
            ref = math.floor(v + Fraction(1, 2)) % (1 << d)
            assert compress(x, d) == ref, (d, x)
        for y in range(1 << d):
            assert compress(decompress(y, d), d) == y, (d, y)   # tính chất trong FIPS
    # vector biên của interface_chung mục 5
    assert compress(832, 1) == 0 and compress(833, 1) == 1
    assert compress(3328, 10) == 0


# ----------------------------------------------------------------------------
# ByteEncode_d = Algorithm 5 + Algorithm 3, rồi gom thành từ 32 bit little-endian
# ----------------------------------------------------------------------------
def byte_encode(F, d):
    """Cài đặt từng dòng của Algorithm 5 (ByteEncode) và Algorithm 3 (BitsToBytes)."""
    assert len(F) == 256 and all(0 <= c < (1 << d) for c in F)
    b = [(F[i] >> j) & 1 for i in range(256) for j in range(d)]     # Alg 5
    B = [0] * (32 * d)
    for i in range(8 * 32 * d):                                     # Alg 3
        B[i // 8] += b[i] << (i % 8)
    return bytes(B)


def to_words(B):
    assert len(B) % 4 == 0
    return [int.from_bytes(B[k:k + 4], "little") for k in range(0, len(B), 4)]


def fast_words(F, d):
    """Cách khác: coi cả đa thức là một số nguyên lớn rồi cắt từng khúc 32 bit."""
    s = sum(c << (d * i) for i, c in enumerate(F))
    return [(s >> (32 * w)) & 0xFFFFFFFF for w in range(8 * d)]


def selfcheck_pack():
    rnd = random.Random(1)
    for d in (1, 4, 10):
        F = [rnd.randrange(1 << d) for _ in range(256)]
        assert to_words(byte_encode(F, d)) == fast_words(F, d)
    # vector của interface_chung mục 5
    def head(coefs, d):
        return byte_encode(coefs + [0] * (256 - len(coefs)), d)
    assert head([1, 0, 1, 1, 0, 0, 0, 1], 1)[:1] == bytes([0x8D])
    assert head([1, 2, 3, 4], 4)[:2] == bytes([0x21, 0x43])
    assert head([1, 2, 3, 4], 10)[:5] == bytes([0x01, 0x08, 0x30, 0x00, 0x01])


def decode_poly(W, d):
    """Đường giải nén: BytesToBits (Alg 4) + ByteDecode_d (Alg 6, d < 12) + Decompress_d."""
    B = b"".join(w.to_bytes(4, "little") for w in W)
    bits = []
    for byte in B:                                   # Alg 4
        C = byte
        for _ in range(8):
            bits.append(C % 2)
            C //= 2
    F = [sum(bits[i * d + j] << j for j in range(d)) for i in range(256)]   # Alg 6
    return [decompress(y, d) for y in F]


# ----------------------------------------------------------------------------
# Toàn bộ đường nén: x -> compress -> đóng gói -> từ 32 bit
# ----------------------------------------------------------------------------
def encode_poly(X, d):
    return to_words(byte_encode([compress(x, d) for x in X], d))


# ----------------------------------------------------------------------------
# Tập đa thức kiểm thử
# ----------------------------------------------------------------------------
def build_polys(seed=20260121):
    rnd = random.Random(seed)
    first, rest = [], []

    # (1) vector của spec chạy qua cả đường nén: dùng x = Decompress(y) để Compress(x) = y
    for d, y_head in ((1, [1, 0, 1, 1, 0, 0, 0, 1]), (4, [1, 2, 3, 4]), (10, [1, 2, 3, 4])):
        y = y_head + [0] * (256 - len(y_head))
        first.append((d, [decompress(v, d) for v in y], "spec"))

    for d in (1, 4, 10):
        # (2) biên
        rest.append((d, [0] * 256, "all0"))
        rest.append((d, [3328] * 256, "all3328"))
        edge = [832, 833, 3328, 0, 1, 1664, 1665, 2497, 2496] + [0] * 247
        rest.append((d, edge, "edge"))
        # (3) quét mọi giá trị x trong [0, 3328]: 14*256 >= 3329
        for k in range(14):
            rest.append((d, [(k * 256 + i) % Q for i in range(256)], "sweep"))
        # (4) x ngẫu nhiên
        for _ in range(15):
            rest.append((d, [rnd.randrange(Q) for _ in range(256)], "rndx"))
        # (5) giá trị đã nén ngẫu nhiên (phủ mọi mẫu bit của ByteEncode)
        for _ in range(6):
            rest.append((d, [decompress(rnd.randrange(1 << d), d) for _ in range(256)], "rndy"))

    rnd.shuffle(rest)          # trộn để d đổi liên tục giữa các đa thức liên tiếp
    return first + rest


def main(outdir):
    selfcheck_compress()
    selfcheck_pack()
    print("selfcheck OK")

    polys = build_polys()
    os.makedirs(os.path.join(outdir, "vectors"), exist_ok=True)

    coefs, dsel, words, dec, exact = [], [], [], [], []
    for idx, (d, X, tag) in enumerate(polys):
        W = encode_poly(X, d)
        assert len(W) == 8 * d
        D = decode_poly(W, d)
        assert D == [decompress(compress(x, d), d) for x in X]   # giải nén(nén(x)) = Decompress(Compress(x))
        is_exact = tag in ("spec", "rndy")                         # x đã là ảnh của Decompress
        if is_exact:
            assert D == X
        coefs += X
        dsel.append(SEL_OF_D[d])
        words += W
        dec += D
        exact.append(1 if is_exact else 0)
        stem = os.path.join(outdir, "vectors", f"poly_d{d}_{idx:04d}")
        with open(stem + ".coef.hex", "w") as f:
            f.write("".join(f"{x:03x}\n" for x in X))
        with open(stem + ".word.hex", "w") as f:
            f.write("".join(f"{w:08x}\n" for w in W))

    with open(os.path.join(outdir, "tb_coef.hex"), "w") as f:
        f.write("".join(f"{x:03x}\n" for x in coefs))
    with open(os.path.join(outdir, "tb_dsel.hex"), "w") as f:
        f.write("".join(f"{s:x}\n" for s in dsel))
    with open(os.path.join(outdir, "tb_word.hex"), "w") as f:
        f.write("".join(f"{w:08x}\n" for w in words))
    with open(os.path.join(outdir, "tb_dec.hex"), "w") as f:
        f.write("".join(f"{x:03x}\n" for x in dec))
    with open(os.path.join(outdir, "tb_exact.hex"), "w") as f:
        f.write("".join(f"{e:x}\n" for e in exact))
    with open(os.path.join(outdir, "tb_params.vh"), "w") as f:
        f.write(f"localparam integer NPOLY  = {len(polys)};\n")
        f.write(f"localparam integer NCOEF  = {len(coefs)};\n")
        f.write(f"localparam integer NWORDS = {len(words)};\n")

    cnt = {d: sum(1 for p in polys if p[0] == d) for d in (1, 4, 10)}
    print(f"{len(polys)} đa thức (d=1: {cnt[1]}, d=4: {cnt[4]}, d=10: {cnt[10]}), "
          f"{len(coefs)} hệ số, {len(words)} từ -> {outdir}")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "vec")