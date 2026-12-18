# Compress / Decompress cho hệ số đa thức (Q = 3329)

Dự án gồm **mô hình tham chiếu bằng Python**, **RTL SystemVerilog** và **testbench** cho hai phép toán `Compress` / `Decompress` trên hệ số modulo `Q = 3329` (dạng thường dùng trong các sơ đồ mật mã lattice như ML-KEM/Kyber), với `d ∈ {1, 4, 10}`.

| Phần | Trạng thái |
|---|---|
| Mô hình Python (compress + decompress) | Hoàn thành, có self-check |
| `decompress` (tổ hợp) + `ciphertext_decoder` (giải gói bitstream) | Hoàn thành, có testbench |
| `compress.sv` | Mới có khung (chưa cài đặt logic) |

## Công thức

```
Compress(x, d)   = round(2^d · x / Q) mod 2^d        x ∈ [0, Q)
Decompress(y, d) = round(Q · y / 2^d)                y ∈ [0, 2^d)
```

Cài đặt số nguyên (không dùng số thực):

```python
compress(x, d)   = ((x << (d + 1)) + Q) // (2 * Q) % (1 << d)
decompress(y, d) = (Q * y + (1 << (d - 1))) >> d
```

## Cấu trúc thư mục

```
.
├── model/
│   ├── Compress/
│   │   ├── compress.py            # Mô hình tham chiếu + sinh vector test compress
│   │   └── compress_d{1,4,10}_{in,exp}.hex
│   └── Decompress/
│       ├── decompress.py          # Mô hình tham chiếu + sinh vector test decompress
│       └── decompress_d{1,4,10}_{in,exp}.hex
├── rtl/
│   ├── compress.sv                # Khung module compress (TODO)
│   └── Decomrpess/                # (tên thư mục đang gõ sai chính tả: "Decomrpess")
│       ├── decompress.sv          # Decompress tổ hợp, 1 hệ số
│       └── ciphertext_decoder.sv  # Giải gói luồng từ 32-bit thành hệ số 12-bit
└── tb/
    └── Decompress/
        ├── tb_decompress.sv           # TB đơn giản, so với vector .hex
        └── tb_ciphetext_decoder.sv    # TB kiểu UVM-lite (agent/scoreboard/SVA)
```

> Các file `.hex` là dữ liệu test do script Python sinh ra, không cần sửa tay.

## Mô hình Python

Chạy trong thư mục tương ứng:

```bash
cd model/Decompress
python3 decompress.py
```

Script sẽ:

1. `selfcheck()`: so sánh bản số nguyên với bản phân số chính xác (`fractions.Fraction`) cho mọi `x ∈ [0, Q)`, và kiểm tra `compress(decompress(y)) == y` cho mọi `y`.
2. Ghi vector test ra các file `.hex`:
   - `compress_d{d}_in.hex` / `_exp.hex`: 3329 giá trị `x` và kết quả mong đợi.
   - `decompress_d{d}_in.hex` / `_exp.hex`: `2^d` giá trị `y` (đầu vào 10 bit, đầu ra 12 bit).

## RTL

### `decompress` (tổ hợp)

| Cổng | Hướng | Rộng | Mô tả |
|---|---|---|---|
| `data_in` | in | 10 | Giá trị nén `y` (đệm 0 phía trước nếu `d < 10`) |
| `d` | in | 4 | Số bit nén: 1, 4 hoặc 10 |
| `data_out` | out | 12 | Hệ số khôi phục trong `[0, 3328]` |

Tính `tmp = y·3329 + 2^(d-1)` rồi lấy `tmp >> d`, tương ứng với công thức số nguyên ở trên.

### `ciphertext_decoder`

Nhận luồng từ 32-bit, tách thành các giá trị `d` bit rồi đưa qua `decompress`. Mỗi đa thức có **256 hệ số**, nên số từ 32-bit trên mỗi đa thức là:

| `d_sel` | `d` | Số từ / đa thức |
|---|---|---|
| `2'b00` | 1 | 8 |
| `2'b01` | 4 | 32 |
| `2'b10` | 10 | 80 |
| `2'b11` | không hợp lệ | báo lỗi `err_proto` |

**Giao diện (handshake valid/ready, reset tích cực mức thấp):**

| Cổng | Hướng | Mô tả |
|---|---|---|
| `clk`, `rst` | in | Clock; `rst` tích cực **mức thấp** |
| `word_valid` / `word_ready` | in / out | Handshake đầu vào (từ 32-bit) |
| `data_in[31:0]` | in | Từ dữ liệu đã đóng gói |
| `last_in` | in | Đánh dấu từ cuối của một đa thức |
| `d_sel[1:0]` | in | Chọn `d`, được chốt ở từ đầu tiên của mỗi đa thức |
| `coeff_valid` / `coeff_ready` | out / in | Handshake đầu ra (hệ số) |
| `data_out[11:0]` | out | Hệ số đã giải nén |
| `last_out` | out | Hệ số thứ 256 của đa thức |
| `err_proto` | out | Cờ lỗi giao thức, **sticky** (chỉ xóa bằng reset) |

**Cách hoạt động:**

- Thanh ghi dịch 64 bit (`shift_reg`) gom các từ 32-bit vào, đẩy ra từng nhóm `d` bit.
- `word_ready` lên khi trong thanh ghi còn chỗ cho thêm một từ (`shift_count <= 32`).
- `coeff_valid` lên khi đã đủ ít nhất `d` bit để lấy ra một hệ số.
- `d` của đa thức đang xuất (`d_out`) tách riêng với `d` của đa thức đang nhận, nên hai đa thức liên tiếp có thể có `d` khác nhau mà không có bong bóng (có cơ chế `d_pending`).
- Hai bộ đếm: `word_count` (từ đã nhận) và `coef_count` (hệ số đã xuất, 0..255).

**Điều kiện báo lỗi (`err_proto`):**

- `d_sel == 3` ở từ đầu tiên của đa thức.
- `last_in` không khớp với vị trí từ cuối thực tế (lên sớm hoặc lên muộn).

## Testbench

### `tb_decompress.sv`

Cấp lần lượt 2 vector `d=1`, 16 vector `d=4`, 1024 vector `d=10` từ các file `.hex`, so `data_out` với giá trị mong đợi và in `PASS / FAIL`.

### `tb_ciphetext_decoder.sv`

Môi trường kiểm tra hướng lớp (class-based) gồm source agent, sink agent, scoreboard và các SVA:

- **SVA:** giữ ổn định dữ liệu khi chưa được nhận, hệ số luôn trong `[0, 3328]`, không có X trên valid/ready/err, `err_proto` là sticky.
- **Các phase kiểm tra:** `smoke_d1/d4/d10`, `back_to_back`, `stress` (stall ngẫu nhiên hai phía), `slow_snk`, rồi các phase lỗi `err_dsel3` và `err_early_last`.
- Kết thúc in `*** TEST PASSED ***` hoặc `*** TEST FAILED ***` kèm thống kê.

### Cách chạy (ví dụ với Vivado xsim)

Các testbench đọc file `.hex` bằng đường dẫn tương đối, nên cần chạy ở nơi có các file này (hoặc copy chúng vào thư mục mô phỏng).

```bash
xvlog -sv rtl/Decomrpess/decompress.sv rtl/Decomrpess/ciphertext_decoder.sv \
          tb/Decompress/tb_decompress.sv tb/Decompress/tb_ciphetext_decoder.sv
xelab tb_decompress -s sim_decompress
xsim sim_decompress -runall

xelab tb_ciphertext_decoder -s sim_decoder
xsim sim_decoder -runall
```
