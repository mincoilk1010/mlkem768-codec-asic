`timescale 1ns/1ps
//============================================================================
// tb_top : testbench tổng cho module `top`
//          (mlkem_compress_enc  +  ciphertext_decoder)
//
// Dùng vector sinh từ gen_vectors.py (tb_coef / tb_dsel / tb_word / tb_dec /
// tb_exact .hex và tb_params.vh).
//
//  Pha ENC      : chỉ đường nén.   x (12 bit) -> từ 32 bit, so với tb_word.hex
//  Pha DEC      : chỉ đường giải nén. từ 32 bit (tb_word.hex) -> hệ số 12 bit,
//                 so với tb_dec.hex (= Decompress(ByteDecode(từ)))
//  Pha LOOPBACK : nối đầu ra nén vào đầu vào giải nén (TB nối dây), kiểm
//                 hệ số ra = tb_dec.hex; với các đa thức đánh dấu "exact"
//                 (x = Decompress(y)) hệ số ra phải bằng đúng hệ số vào.
//  Mỗi pha chạy với valid/ready ngẫu nhiên nhiều mức.
//  Test lỗi có định hướng: ENC (4 test), DEC (3 test).
//  Kiểm thêm: valid giữ ổn định tới khi được nhận, không có X, không dư dữ liệu.
//
// Giả định về ciphertext_decoder (theo interface_chung): d_sel được lấy mẫu ở
// beat đầu và giữ cả đa thức; last ở từ cuối; đầu ra có last ở hệ số thứ 256;
// err_proto bật khi last sai vị trí hoặc d_sel = 3. Nếu B định nghĩa khác,
// chỉnh các test lỗi DEC.
//
// Vivado: nhớ `run all` (mặc định xsim chỉ chạy 1000 ns) và add thư mục chứa
// tb_params.vh vào include path.
//============================================================================
module top_tb;

    `include "tb_params.vh"            // NPOLY, NCOEF, NWORDS

    localparam integer CLK_PERIOD = 10;

    // Thư mục chứa các file .hex. Sửa cho khớp máy bạn, hoặc truyền +VEC_DIR=...
    string vec_dir = "/home/minh-bui/Desktop/doan2/model/vec";

    //------------------------------------------------------------------------
    // Clock, reset, điều khiển chung
    //------------------------------------------------------------------------
    reg clk = 1'b0;
    always #(CLK_PERIOD/2) clk = ~clk;

    reg     rst_n;
    // mode: 0 rảnh | 1 ENC | 2 DEC | 3 LOOPBACK | 4 lỗi ENC (lái tay) | 5 lỗi DEC (lái tay)
    integer mode;
    integer p_in;            // xác suất (%) valid của bộ lái ngẫu nhiên
    integer p_out;           // xác suất (%) ready của bộ thu ngẫu nhiên
    integer errs;

    wire run_enc = (mode == 1) || (mode == 3);
    wire run_dec = (mode == 2);

    //------------------------------------------------------------------------
    // Dữ liệu golden
    //------------------------------------------------------------------------
    reg [11:0] coef_mem  [0:NCOEF-1];     // hệ số đầu vào x
    reg [1:0]  dsel_mem  [0:NPOLY-1];     // d_sel của từng đa thức
    reg [31:0] word_mem  [0:NWORDS-1];    // từ 32 bit mong đợi của đường nén
    reg [11:0] dec_mem   [0:NCOEF-1];     // hệ số mong đợi của đường giải nén
    reg        exact_mem [0:NPOLY-1];     // 1: loopback phải trả đúng hệ số vào

    // số từ 32 bit của một đa thức: d=1 -> 8, d=4 -> 32, d=10 -> 80
    function integer wpp_of(input [1:0] s);
        begin
            case (s)
                2'd0:    wpp_of = 8;
                2'd1:    wpp_of = 32;
                default: wpp_of = 80;
            endcase
        end
    endfunction

    //------------------------------------------------------------------------
    // Các cổng của DUT
    //------------------------------------------------------------------------
    // đầu ra của DUT
    wire        enc_s_coef_ready;
    wire        enc_m_word_valid;
    wire [31:0] enc_m_word_data;
    wire        enc_m_word_last;
    wire        enc_err_range;
    wire        enc_err_proto;
    wire        dec_s_word_ready;
    wire        dec_m_coef_valid;
    wire [11:0] dec_m_coef_data;
    wire        dec_m_coef_last;
    wire        dec_err_proto;

    // nguồn lái ngẫu nhiên
    reg        edrv_valid = 1'b0;   reg [11:0] edrv_data = 12'd0;
    reg        edrv_last  = 1'b0;   reg [1:0]  edrv_dsel = 2'd0;
    reg        erdy_rand  = 1'b0;
    reg        ddrv_valid = 1'b0;   reg [31:0] ddrv_data = 32'd0;
    reg        ddrv_last  = 1'b0;   reg [1:0]  ddrv_dsel = 2'd0;
    reg        drdy_rand  = 1'b0;
    // nguồn lái tay (test lỗi)
    reg        man_ev  = 1'b0;      reg [11:0] man_ed  = 12'd0;
    reg        man_el  = 1'b0;      reg [1:0]  man_eds = 2'd0;
    reg        man_dv  = 1'b0;      reg [31:0] man_dd  = 32'd0;
    reg        man_dl  = 1'b0;      reg [1:0]  man_dds = 2'd0;

    // chỉ số đa thức của luồng từ đường nén (dùng để suy ra d_sel cho loopback)
    integer ewi, ewp, ewk;
    wire [1:0] lb_dsel = (ewp < NPOLY) ? dsel_mem[ewp] : 2'd0;

    // đầu vào của DUT (chọn nguồn theo mode)
    wire        enc_s_coef_valid = (mode == 4) ? man_ev  : edrv_valid;
    wire [11:0] enc_s_coef_data  = (mode == 4) ? man_ed  : edrv_data;
    wire        enc_s_coef_last  = (mode == 4) ? man_el  : edrv_last;
    wire [1:0]  enc_s_d_sel      = (mode == 4) ? man_eds : edrv_dsel;
    wire        enc_m_word_ready = (mode == 3) ? dec_s_word_ready :
                                   (mode == 4) ? 1'b1 : erdy_rand;

    wire        dec_s_word_valid = (mode == 3) ? enc_m_word_valid :
                                   (mode == 5) ? man_dv : ddrv_valid;
    wire [31:0] dec_s_word_data  = (mode == 3) ? enc_m_word_data :
                                   (mode == 5) ? man_dd : ddrv_data;
    wire        dec_s_word_last  = (mode == 3) ? enc_m_word_last :
                                   (mode == 5) ? man_dl : ddrv_last;
    wire [1:0]  dec_s_d_sel      = (mode == 3) ? lb_dsel :
                                   (mode == 5) ? man_dds : ddrv_dsel;
    wire        dec_m_coef_ready = (mode == 5) ? 1'b1 : drdy_rand;

    //------------------------------------------------------------------------
    // DUT
    //------------------------------------------------------------------------
    top dut (
        .clk              (clk),
        .rst_n            (rst_n),

        .enc_s_coef_valid (enc_s_coef_valid),
        .enc_s_coef_ready (enc_s_coef_ready),
        .enc_s_coef_data  (enc_s_coef_data),
        .enc_s_coef_last  (enc_s_coef_last),
        .enc_s_d_sel      (enc_s_d_sel),
        .enc_m_word_valid (enc_m_word_valid),
        .enc_m_word_ready (enc_m_word_ready),
        .enc_m_word_data  (enc_m_word_data),
        .enc_m_word_last  (enc_m_word_last),
        .enc_err_range    (enc_err_range),
        .enc_err_proto    (enc_err_proto),

        .dec_s_word_valid (dec_s_word_valid),
        .dec_s_word_ready (dec_s_word_ready),
        .dec_s_word_data  (dec_s_word_data),
        .dec_s_word_last  (dec_s_word_last),
        .dec_s_d_sel      (dec_s_d_sel),
        .dec_m_coef_valid (dec_m_coef_valid),
        .dec_m_coef_ready (dec_m_coef_ready),
        .dec_m_coef_data  (dec_m_coef_data),
        .dec_m_coef_last  (dec_m_coef_last),
        .dec_err_proto    (dec_err_proto)
    );

    //------------------------------------------------------------------------
    // Bộ lái ngẫu nhiên: hệ số vào đường nén
    //   ebi = số beat đã được nhận; beat đang đặt trên bus luôn là beat ebi.
    //   valid đã lên 1 thì giữ nguyên dữ liệu cho tới khi được nhận.
    //------------------------------------------------------------------------
    integer ebi;
    always @(posedge clk) begin : enc_driver
        integer nb;
        reg     accepted;
        if (!run_enc) begin
            ebi        <= 0;
            edrv_valid <= 1'b0;
        end else begin
            accepted = edrv_valid && enc_s_coef_ready;
            nb       = accepted ? (ebi + 1) : ebi;
            ebi     <= nb;
            if (!edrv_valid || accepted) begin
                if ((nb < NCOEF) && (($urandom % 100) < p_in)) begin
                    edrv_valid <= 1'b1;
                    edrv_data  <= coef_mem[nb];
                    edrv_last  <= ((nb % 256) == 255);
                    edrv_dsel  <= dsel_mem[nb / 256];
                end else begin
                    edrv_valid <= 1'b0;
                end
            end
        end
    end

    //------------------------------------------------------------------------
    // Bộ lái ngẫu nhiên: từ 32 bit vào đường giải nén (từ tb_word.hex)
    //   d_sel và last được suy ra từ vị trí từ trong đa thức.
    //------------------------------------------------------------------------
    integer dbi, dpoly, dk;
    always @(posedge clk) begin : dec_driver
        integer np, nk, nb;
        reg     accepted;
        if (!run_dec) begin
            ddrv_valid <= 1'b0;
            dbi <= 0;  dpoly <= 0;  dk <= 0;
        end else begin
            accepted = ddrv_valid && dec_s_word_ready;
            np = dpoly;  nk = dk;  nb = dbi;
            if (accepted) begin
                nb = dbi + 1;
                if (dk == wpp_of(dsel_mem[dpoly]) - 1) begin
                    nk = 0;  np = dpoly + 1;
                end else begin
                    nk = dk + 1;
                end
            end
            dbi <= nb;  dpoly <= np;  dk <= nk;
            if (!ddrv_valid || accepted) begin
                if ((np < NPOLY) && (($urandom % 100) < p_in)) begin
                    ddrv_valid <= 1'b1;
                    ddrv_data  <= word_mem[nb];
                    ddrv_last  <= (nk == wpp_of(dsel_mem[np]) - 1);
                    ddrv_dsel  <= dsel_mem[np];
                end else begin
                    ddrv_valid <= 1'b0;
                end
            end
        end
    end

    // ready ngẫu nhiên của các bộ thu
    always @(posedge clk) begin
        erdy_rand <= (($urandom % 100) < p_out);
        drdy_rand <= (($urandom % 100) < p_out);
    end

    //------------------------------------------------------------------------
    // Bộ thu 1: luồng từ 32 bit của đường nén (mode 1 và 3)
    //------------------------------------------------------------------------
    wire enc_mon_en = (mode == 1) || (mode == 3);
    always @(posedge clk) begin : enc_monitor
        integer wpp;
        reg     exp_last;
        if (!enc_mon_en) begin
            ewi <= 0;  ewp <= 0;  ewk <= 0;
        end else if (enc_m_word_valid && enc_m_word_ready) begin
            if (ewi >= NWORDS) begin
                errs = errs + 1;
                if (errs <= 20) $display("[%0t] LOI ENC: nhan them tu thua (ewi=%0d)", $time, ewi);
            end else begin
                wpp      = wpp_of(dsel_mem[ewp]);
                exp_last = (ewk == wpp - 1);
                if (enc_m_word_data !== word_mem[ewi]) begin
                    errs = errs + 1;
                    if (errs <= 20)
                        $display("[%0t] LOI ENC DATA: da thuc %0d (d_sel=%0d) tu %0d: DUT=%08h, expected=%08h",
                                 $time, ewp, dsel_mem[ewp], ewk, enc_m_word_data, word_mem[ewi]);
                end
                if (enc_m_word_last !== exp_last) begin
                    errs = errs + 1;
                    if (errs <= 20)
                        $display("[%0t] LOI ENC LAST: da thuc %0d tu %0d: DUT=%b, expected=%b",
                                 $time, ewp, ewk, enc_m_word_last, exp_last);
                end
                if (ewk == wpp - 1) begin
                    ewk <= 0;  ewp <= ewp + 1;
                end else begin
                    ewk <= ewk + 1;
                end
            end
            ewi <= ewi + 1;
        end
    end

    //------------------------------------------------------------------------
    // Bộ thu 2: luồng hệ số 12 bit của đường giải nén (mode 2 và 3)
    //------------------------------------------------------------------------
    integer dci;
    wire dec_mon_en = (mode == 2) || (mode == 3);
    always @(posedge clk) begin : dec_monitor
        reg exp_last;
        if (!dec_mon_en) begin
            dci <= 0;
        end else if (dec_m_coef_valid && dec_m_coef_ready) begin
            if (dci >= NCOEF) begin
                errs = errs + 1;
                if (errs <= 20) $display("[%0t] LOI DEC: nhan them he so thua (dci=%0d)", $time, dci);
            end else begin
                exp_last = ((dci % 256) == 255);
                if (dec_m_coef_data !== dec_mem[dci]) begin
                    errs = errs + 1;
                    if (errs <= 20)
                        $display("[%0t] LOI DEC DATA: da thuc %0d he so %0d: DUT=%03h, expected=%03h",
                                 $time, dci / 256, dci % 256, dec_m_coef_data, dec_mem[dci]);
                end
                if (dec_m_coef_last !== exp_last) begin
                    errs = errs + 1;
                    if (errs <= 20)
                        $display("[%0t] LOI DEC LAST: da thuc %0d he so %0d: DUT=%b, expected=%b",
                                 $time, dci / 256, dci % 256, dec_m_coef_last, exp_last);
                end
                if ((mode == 3) && exact_mem[dci / 256] && (dec_m_coef_data !== coef_mem[dci])) begin
                    errs = errs + 1;
                    if (errs <= 20)
                        $display("[%0t] LOI LOOPBACK: da thuc %0d he so %0d: ra=%03h, vao=%03h (phai bang nhau)",
                                 $time, dci / 256, dci % 256, dec_m_coef_data, coef_mem[dci]);
                end
            end
            dci <= dci + 1;
        end
    end

    //------------------------------------------------------------------------
    // Kiểm luật handshake và X trên hai luồng đầu ra
    //------------------------------------------------------------------------
    reg        epv = 1'b0, epr = 1'b0, epl = 1'b0;   reg [31:0] epd = 32'd0;
    reg        dpv = 1'b0, dpr = 1'b0, dpl = 1'b0;   reg [11:0] dpd = 12'd0;
    always @(posedge clk) begin : hs_check
        if (mode != 0) begin
            if (epv && !epr) begin
                if (!enc_m_word_valid) begin
                    errs = errs + 1;
                    if (errs <= 20) $display("[%0t] LOI HANDSHAKE ENC: valid ha xuong khi chua duoc nhan", $time);
                end else if ((enc_m_word_data !== epd) || (enc_m_word_last !== epl)) begin
                    errs = errs + 1;
                    if (errs <= 20) $display("[%0t] LOI HANDSHAKE ENC: data/last doi khi dang cho ready", $time);
                end
            end
            if (dpv && !dpr) begin
                if (!dec_m_coef_valid) begin
                    errs = errs + 1;
                    if (errs <= 20) $display("[%0t] LOI HANDSHAKE DEC: valid ha xuong khi chua duoc nhan", $time);
                end else if ((dec_m_coef_data !== dpd) || (dec_m_coef_last !== dpl)) begin
                    errs = errs + 1;
                    if (errs <= 20) $display("[%0t] LOI HANDSHAKE DEC: data/last doi khi dang cho ready", $time);
                end
            end
            if (enc_m_word_valid && ((^{enc_m_word_data, enc_m_word_last}) === 1'bx)) begin
                errs = errs + 1;
                if (errs <= 20) $display("[%0t] LOI: ENC co X tren dau ra khi valid", $time);
            end
            if (dec_m_coef_valid && ((^{dec_m_coef_data, dec_m_coef_last}) === 1'bx)) begin
                errs = errs + 1;
                if (errs <= 20) $display("[%0t] LOI: DEC co X tren dau ra khi valid", $time);
            end
        end
        epv <= (mode != 0) ? enc_m_word_valid : 1'b0;
        epr <= enc_m_word_ready;  epd <= enc_m_word_data;  epl <= enc_m_word_last;
        dpv <= (mode != 0) ? dec_m_coef_valid : 1'b0;
        dpr <= dec_m_coef_ready;  dpd <= dec_m_coef_data;  dpl <= dec_m_coef_last;
    end

    // đếm đầu ra trong test lỗi
    integer ew_cnt, ew_last, dw_cnt;
    always @(posedge clk) begin
        if ((mode == 4) && enc_m_word_valid && enc_m_word_ready) begin
            ew_cnt = ew_cnt + 1;
            if (enc_m_word_last) ew_last = ew_last + 1;
        end
        if ((mode == 5) && dec_m_coef_valid && dec_m_coef_ready) dw_cnt = dw_cnt + 1;
    end

    //------------------------------------------------------------------------
    // Pha chạy ngẫu nhiên
    //------------------------------------------------------------------------
    function phase_done(input integer m);
        begin
            case (m)
                1:       phase_done = (ewi >= NWORDS);
                2:       phase_done = (dci >= NCOEF);
                3:       phase_done = (ewi >= NWORDS) && (dci >= NCOEF);
                default: phase_done = 1'b1;
            endcase
        end
    endfunction

    task run_phase(input integer m, input integer pin, input integer pout);
        integer cyc, limit;
        reg     timed_out, bad;
        begin
            limit     = NCOEF * 60 + 20000;
            timed_out = 1'b0;
            @(negedge clk);
            mode = 0;  rst_n = 1'b0;
            repeat (4) @(negedge clk);
            rst_n = 1'b1;
            repeat (3) @(negedge clk);
            p_in = pin;  p_out = pout;  cyc = 0;
            mode = m;

            while (!phase_done(m) && (cyc < limit)) begin
                @(posedge clk);
                cyc = cyc + 1;
            end
            if (!phase_done(m)) begin
                timed_out = 1'b1;
                errs = errs + 1;
                $display("LOI: TIMEOUT mode %0d (p_in=%0d, p_out=%0d): ENC %0d/%0d tu, DEC %0d/%0d he so",
                         m, pin, pout, ewi, NWORDS, dci, NCOEF);
            end

            repeat (100) @(posedge clk);       // chờ xem có dữ liệu thừa không
            bad = 1'b0;
            if (!timed_out) begin
                if (((m == 1) || (m == 3)) && (ewi != NWORDS)) bad = 1'b1;
                if (((m == 2) || (m == 3)) && (dci != NCOEF))  bad = 1'b1;
            end
            if (bad) begin
                errs = errs + 1;
                $display("LOI: mode %0d (p_in=%0d, p_out=%0d): so luong khong khop (ENC %0d/%0d tu, DEC %0d/%0d he so)",
                         m, pin, pout, ewi, NWORDS, dci, NCOEF);
            end
            if (enc_err_range || enc_err_proto || dec_err_proto) begin
                errs = errs + 1;
                $display("LOI: mode %0d: co loi bat len tren du lieu hop le (enc_range=%b enc_proto=%b dec_proto=%b)",
                         m, enc_err_range, enc_err_proto, dec_err_proto);
            end
            $display("mode %0d (%0s) p_in=%0d%% p_out=%0d%%: %0d tu, %0d he so, %0d chu ky",
                     m, (m == 1) ? "ENC" : (m == 2) ? "DEC" : "LOOPBACK", pin, pout, ewi, dci, cyc);
            @(negedge clk);
            mode = 0;
        end
    endtask

    //------------------------------------------------------------------------
    // Lái tay (test lỗi)
    //------------------------------------------------------------------------
    task send_enc_beat(input [11:0] x, input last, input [1:0] ds);
        begin
            @(negedge clk);
            man_ev = 1'b1;  man_ed = x;  man_el = last;  man_eds = ds;
            @(posedge clk);
            while (!enc_s_coef_ready) @(posedge clk);   // giá trị đọc được là trước cạnh clock
        end
    endtask

    task send_dec_word(input [31:0] w, input last, input [1:0] ds, output reg stuck);
        integer t;
        begin
            @(negedge clk);
            man_dv = 1'b1;  man_dd = w;  man_dl = last;  man_dds = ds;
            @(posedge clk);
            t = 0;
            while (!dec_s_word_ready && (t < 2000)) begin
                @(posedge clk);
                t = t + 1;
            end
            stuck = (t >= 2000);
        end
    endtask

    task reset_for(input integer m);
        begin
            @(negedge clk);
            mode = m;  man_ev = 1'b0;  man_dv = 1'b0;
            rst_n = 1'b0;
            repeat (4) @(negedge clk);
            rst_n = 1'b1;
            repeat (3) @(negedge clk);
            ew_cnt = 0;  ew_last = 0;  dw_cnt = 0;
        end
    endtask

    // kind 1: x = 3329 | 2: last ở hệ số 100 | 3: d_sel = 3 | 4: thiếu last ở hệ số 256
    task err_test_enc(input integer kind);
        integer    i, nbeats, exp_words, exp_lasts;
        reg [11:0] x;
        reg        last, exp_range, exp_proto, bad;
        reg [1:0]  ds;
        begin
            reset_for(4);
            ds = 2'd2;  nbeats = 256;
            exp_range = 1'b0;  exp_proto = 1'b0;  exp_words = 80;  exp_lasts = 1;
            case (kind)
                1: exp_range = 1'b1;
                2: begin nbeats = 100; exp_proto = 1'b1; exp_words = -1; end
                3: begin ds = 2'd3;    exp_proto = 1'b1; end
                4: begin exp_proto = 1'b1; exp_lasts = 0; end
                default: ;
            endcase
            for (i = 0; i < nbeats; i = i + 1) begin
                x = (i * 37) % 3329;
                if ((kind == 1) && (i == 10)) x = 12'd3329;
                last = (i == nbeats - 1);
                if (kind == 4) last = 1'b0;
                send_enc_beat(x, last, ds);
            end
            @(negedge clk);
            man_ev = 1'b0;
            repeat (400) @(posedge clk);
            bad = 1'b0;
            if (enc_err_range !== exp_range) bad = 1'b1;
            if (enc_err_proto !== exp_proto) bad = 1'b1;
            if (dec_err_proto !== 1'b0)      bad = 1'b1;
            if ((exp_words >= 0) && (ew_cnt != exp_words)) bad = 1'b1;
            if (ew_last != exp_lasts) bad = 1'b1;
            if (bad) begin
                errs = errs + 1;
                $display("LOI test loi ENC %0d: range=%b (can %b), proto=%b (can %b), dec_proto=%b, %0d tu (can %0d), %0d tu last (can %0d)",
                         kind, enc_err_range, exp_range, enc_err_proto, exp_proto, dec_err_proto,
                         ew_cnt, exp_words, ew_last, exp_lasts);
            end else begin
                $display("ok   test loi ENC %0d: range=%b proto=%b, %0d tu, %0d tu last",
                         kind, enc_err_range, enc_err_proto, ew_cnt, ew_last);
            end
            mode = 0;
        end
    endtask

    // kind 1: d_sel = 3 | 2: last sớm (từ thứ 5 của đa thức d=4) | 3: thiếu last (8 từ của d=1)
    task err_test_dec(input integer kind);
        integer   i, nwords;
        reg [1:0] ds;
        reg       last, stuck, hang, bad;
        begin
            reset_for(5);
            hang = 1'b0;
            ds = 2'd0;  nwords = 8;
            case (kind)
                1: begin ds = 2'd3; nwords = 8; end
                2: begin ds = 2'd1; nwords = 5; end
                3: begin ds = 2'd0; nwords = 8; end
                default: ;
            endcase
            for (i = 0; i < nwords; i = i + 1) begin
                last = (i == nwords - 1);
                if (kind == 3) last = 1'b0;
                send_dec_word(32'h01234567 + i, last, ds, stuck);
                if (stuck) hang = 1'b1;
            end
            @(negedge clk);
            man_dv = 1'b0;
            repeat (400) @(posedge clk);
            bad = 1'b0;
            if (dec_err_proto !== 1'b1) bad = 1'b1;
            if (enc_err_range !== 1'b0) bad = 1'b1;
            if (enc_err_proto !== 1'b0) bad = 1'b1;
            if (hang) bad = 1'b1;
            if (bad) begin
                errs = errs + 1;
                $display("LOI test loi DEC %0d: dec_proto=%b (can 1), hang=%b (can 0), enc_range=%b enc_proto=%b (can 0)",
                         kind, dec_err_proto, hang, enc_err_range, enc_err_proto);
            end else begin
                $display("ok   test loi DEC %0d: dec_proto=%b, %0d he so ra", kind, dec_err_proto, dw_cnt);
            end
            mode = 0;
        end
    endtask

    //------------------------------------------------------------------------
    // Trình tự chạy
    //------------------------------------------------------------------------
    integer k;
    initial begin
        errs = 0;  mode = 0;  rst_n = 1'b0;  p_in = 100;  p_out = 100;
        ew_cnt = 0;  ew_last = 0;  dw_cnt = 0;

        if (!$value$plusargs("VEC_DIR=%s", vec_dir)) ;     // không truyền thì dùng mặc định ở trên
        if ((vec_dir.len() > 0) && (vec_dir[vec_dir.len() - 1] != 8'h2F)) vec_dir = {vec_dir, "/"};

        $readmemh({vec_dir, "tb_coef.hex"},  coef_mem);
        $readmemh({vec_dir, "tb_dsel.hex"},  dsel_mem);
        $readmemh({vec_dir, "tb_word.hex"},  word_mem);
        $readmemh({vec_dir, "tb_dec.hex"},   dec_mem);
        $readmemh({vec_dir, "tb_exact.hex"}, exact_mem);

        if (((^coef_mem[0])  === 1'bx) || ((^coef_mem[NCOEF-1])    === 1'bx) ||
            ((^dsel_mem[0])  === 1'bx) || ((^dsel_mem[NPOLY-1])    === 1'bx) ||
            ((^word_mem[0])  === 1'bx) || ((^word_mem[NWORDS-1])   === 1'bx) ||
            ((^dec_mem[0])   === 1'bx) || ((^dec_mem[NCOEF-1])     === 1'bx) ||
            ((^exact_mem[0]) === 1'bx) || ((^exact_mem[NPOLY-1])   === 1'bx)) begin
            $display("FAIL: khong doc duoc cac file .hex trong '%0s' (kiem tra vec_dir / +VEC_DIR)", vec_dir);
            $finish;
        end
        $display("=== tb_top: %0d da thuc, %0d he so, %0d tu, thu muc '%0s' ===", NPOLY, NCOEF, NWORDS, vec_dir);

        // 1) chỉ đường nén
        run_phase(1, 100, 100);
        run_phase(1, 100,  50);
        run_phase(1,  50, 100);
        run_phase(1,  30,  30);
        // 2) chỉ đường giải nén
        run_phase(2, 100, 100);
        run_phase(2, 100,  50);
        run_phase(2,  50, 100);
        run_phase(2,  30,  30);
        // 3) loopback nén -> giải nén
        run_phase(3, 100, 100);
        run_phase(3, 100,  50);
        run_phase(3,  50, 100);
        run_phase(3,  30,  30);
        run_phase(3,  80,  20);
        // 4) test lỗi
        for (k = 1; k <= 4; k = k + 1) err_test_enc(k);
        for (k = 1; k <= 3; k = k + 1) err_test_dec(k);

        $display("----------------------------------------------");
        if (errs == 0) $display("PASS: khong co loi");
        else           $display("FAIL: %0d loi", errs);
        $display("----------------------------------------------");
        $finish;
    end

    // watchdog toàn cục
    initial begin
        #(CLK_PERIOD * 50000000);
        $display("FAIL: TIMEOUT toan cuc");
        $finish;
    end

endmodule