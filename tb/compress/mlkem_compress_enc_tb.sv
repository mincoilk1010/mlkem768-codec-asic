`timescale 1ns/1ps
//============================================================================
// tb_mlkem_compress_enc
//
// Kiểm tra mlkem_compress_enc (compress + mlkem_word_packer) bằng vector sinh
// từ gen_vectors.py.
//
//  Phần 1: 5 pha chạy toàn bộ tập đa thức, valid/ready ngẫu nhiên khác nhau.
//          Mỗi từ ra được so với tb_word.hex, kèm kiểm o_word_last.
//  Phần 2: 4 test lỗi có định hướng (x >= 3329, last sớm, d_sel = 3, thiếu last).
//  Kiểm thêm trong suốt quá trình chạy:
//    - o_word_valid đã bật thì phải giữ nguyên data/last cho tới khi được nhận
//    - không có X trên đầu ra khi valid
//    - không nhận thừa từ sau khi đủ NWORDS
//    - đếm chu kỳ trống ở cổng vào (valid=1, ready=0) khi phía sau luôn sẵn sàng
//
// Cách chạy (trong thư mục chứa các file .hex và tb_params.vh do gen_vectors.py sinh):
//   iverilog -g2012 -I. -o tb.vvp tb_mlkem_compress_enc.sv compress.sv \
//            mlkem_word_packer.sv mlkem_compress_enc.sv && vvp tb.vvp
//============================================================================
module mlkem_compress_enc_tb;

    `include "tb_params.vh"          // NPOLY, NCOEF, NWORDS

    localparam integer CLK_PERIOD       = 10;
    // 1: coi chu kỳ trống ở cổng vào (khi phía sau luôn sẵn sàng) là lỗi.
    // Bản packer không skid sẽ có chu kỳ trống nên mặc định chỉ in thông tin.
    localparam integer STRICT_NO_BUBBLE = 0;

    //------------------------------------------------------------------------
    // Clock và điều khiển chung
    //------------------------------------------------------------------------
    reg clk = 1'b0;
    always #(CLK_PERIOD/2) clk = ~clk;

    reg     arstn;
    reg     run_en;          // 1: bộ lái/bộ thu ngẫu nhiên đang chạy
    reg     err_mode;        // 1: test lỗi có định hướng (lái bằng tay)
    integer p_in;            // xác suất (%) valid ở mỗi chu kỳ
    integer p_out;           // xác suất (%) ready ở mỗi chu kỳ
    integer errs;            // tổng số lỗi

    //------------------------------------------------------------------------
    // Nguồn lái: ngẫu nhiên (drv_*) hoặc bằng tay (man_*)
    //------------------------------------------------------------------------
    reg        drv_valid = 1'b0;
    reg [11:0] drv_data  = 12'd0;
    reg        drv_last  = 1'b0;
    reg [1:0]  drv_dsel  = 2'd0;
    reg        rdy_rand  = 1'b0;

    reg        man_valid = 1'b0;
    reg [11:0] man_data  = 12'd0;
    reg        man_last  = 1'b0;
    reg [1:0]  man_dsel  = 2'd0;

    wire        i_coef_valid = err_mode ? man_valid : drv_valid;
    wire [11:0] i_coef_data  = err_mode ? man_data  : drv_data;
    wire        i_coef_last  = err_mode ? man_last  : drv_last;
    wire [1:0]  i_d_sel      = err_mode ? man_dsel  : drv_dsel;
    wire        i_word_ready = err_mode ? 1'b1      : rdy_rand;

    wire        o_coef_ready;
    wire        o_word_valid;
    wire [31:0] o_word_data;
    wire        o_word_last;
    wire        o_err_range;
    wire        o_err_proto;

    //------------------------------------------------------------------------
    // DUT
    //------------------------------------------------------------------------
    mlkem_compress_enc dut (
        .clk          (clk),
        .arstn        (arstn),
        .i_coef_valid (i_coef_valid),
        .o_coef_ready (o_coef_ready),
        .i_coef_data  (i_coef_data),
        .i_coef_last  (i_coef_last),
        .i_d_sel      (i_d_sel),
        .o_word_valid (o_word_valid),
        .i_word_ready (i_word_ready),
        .o_word_data  (o_word_data),
        .o_word_last  (o_word_last),
        .o_err_range  (o_err_range),
        .o_err_proto  (o_err_proto)
    );

    //------------------------------------------------------------------------
    // Dữ liệu golden
    //------------------------------------------------------------------------
    reg [11:0] coef_mem [0:NCOEF-1];
    reg [1:0]  dsel_mem [0:NPOLY-1];
    reg [31:0] word_mem [0:NWORDS-1];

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
    // Bộ lái ngẫu nhiên phía hệ số
    //   bi = số beat đã được nhận; beat đang đặt trên bus (nếu valid) luôn là beat bi.
    //   valid đã lên 1 thì giữ nguyên data/last/d_sel cho tới khi được nhận.
    //------------------------------------------------------------------------
    integer bi;
    always @(posedge clk) begin : driver
        integer nb;
        reg     accepted;
        if (!run_en) begin
            bi        <= 0;
            drv_valid <= 1'b0;
        end else begin
            accepted = drv_valid && o_coef_ready;
            nb       = accepted ? (bi + 1) : bi;
            bi      <= nb;
            if (!drv_valid || accepted) begin
                if ((nb < NCOEF) && (($urandom % 100) < p_in)) begin
                    drv_valid <= 1'b1;
                    drv_data  <= coef_mem[nb];
                    drv_last  <= ((nb % 256) == 255);
                    drv_dsel  <= dsel_mem[nb / 256];
                end else begin
                    drv_valid <= 1'b0;
                end
            end
        end
    end

    // ready ngẫu nhiên phía từ 32 bit
    always @(posedge clk) rdy_rand <= (($urandom % 100) < p_out);

    //------------------------------------------------------------------------
    // Bộ thu: so từng từ ra với golden
    //------------------------------------------------------------------------
    integer wi, wp, wk;      // chỉ số từ toàn cục, chỉ số đa thức, chỉ số từ trong đa thức
    always @(posedge clk) begin : monitor
        integer wpp;
        reg     exp_last;
        if (!run_en) begin
            wi <= 0;  wp <= 0;  wk <= 0;
        end else if (o_word_valid && i_word_ready) begin
            if (wi >= NWORDS) begin
                errs = errs + 1;
                if (errs <= 20)
                    $display("[%0t] LOI: nhan them tu thua (wi=%0d)", $time, wi);
            end else begin
                wpp      = wpp_of(dsel_mem[wp]);
                exp_last = (wk == wpp - 1);
                if (o_word_data !== word_mem[wi]) begin
                    errs = errs + 1;
                    if (errs <= 20)
                        $display("[%0t] LOI DATA: da thuc %0d (d_sel=%0d) tu %0d: DUT=%08h, expected=%08h",
                                 $time, wp, dsel_mem[wp], wk, o_word_data, word_mem[wi]);
                end
                if (o_word_last !== exp_last) begin
                    errs = errs + 1;
                    if (errs <= 20)
                        $display("[%0t] LOI LAST: da thuc %0d tu %0d: DUT=%b, expected=%b",
                                 $time, wp, wk, o_word_last, exp_last);
                end
                if (wk == wpp - 1) begin
                    wk <= 0;  wp <= wp + 1;
                end else begin
                    wk <= wk + 1;
                end
            end
            wi <= wi + 1;
        end
    end

    //------------------------------------------------------------------------
    // Kiểm luật handshake phía từ ra (valid giữ ổn định, không có X)
    //------------------------------------------------------------------------
    reg        pv = 1'b0, pr = 1'b0, pl = 1'b0;
    reg [31:0] pd = 32'd0;
    always @(posedge clk) begin : hs_check
        if (run_en || err_mode) begin
            if (pv && !pr) begin
                if (!o_word_valid) begin
                    errs = errs + 1;
                    if (errs <= 20) $display("[%0t] LOI HANDSHAKE: o_word_valid ha xuong khi chua duoc nhan", $time);
                end else if ((o_word_data !== pd) || (o_word_last !== pl)) begin
                    errs = errs + 1;
                    if (errs <= 20) $display("[%0t] LOI HANDSHAKE: data/last doi khi dang cho ready", $time);
                end
            end
            if (o_word_valid && ((^{o_word_data, o_word_last}) === 1'bx)) begin
                errs = errs + 1;
                if (errs <= 20) $display("[%0t] LOI: dau ra co X khi valid", $time);
            end
        end
        pv <= (run_en || err_mode) ? o_word_valid : 1'b0;
        pr <= i_word_ready;
        pd <= o_word_data;
        pl <= o_word_last;
    end

    // đếm chu kỳ trống ở cổng vào (valid=1 nhưng ready=0)
    integer bubbles;
    always @(posedge clk)
        if (run_en && drv_valid && !o_coef_ready) bubbles = bubbles + 1;

    // đếm từ ra trong test lỗi
    integer ew_cnt, ew_last;
    always @(posedge clk)
        if (err_mode && o_word_valid && i_word_ready) begin
            ew_cnt = ew_cnt + 1;
            if (o_word_last) ew_last = ew_last + 1;
        end

    //------------------------------------------------------------------------
    // Pha chạy ngẫu nhiên
    //------------------------------------------------------------------------
    task run_phase(input integer pin, input integer pout);
        integer cyc, limit;
        reg     timed_out;
        begin
            limit     = NCOEF * 60 + 10000;
            timed_out = 1'b0;
            @(negedge clk);
            run_en = 1'b0;  err_mode = 1'b0;
            arstn  = 1'b0;
            repeat (3) @(negedge clk);
            arstn  = 1'b1;
            repeat (2) @(negedge clk);
            p_in = pin;  p_out = pout;  bubbles = 0;  cyc = 0;
            run_en = 1'b1;

            while ((wi < NWORDS) && (cyc < limit)) begin
                @(posedge clk);
                cyc = cyc + 1;
            end
            if (wi < NWORDS) begin
                timed_out = 1'b1;
                errs = errs + 1;
                $display("LOI: TIMEOUT pha (p_in=%0d, p_out=%0d): chi nhan %0d/%0d tu", pin, pout, wi, NWORDS);
            end

            repeat (50) @(posedge clk);          // chờ xem có từ thừa không
            if (!timed_out && (wi != NWORDS)) begin
                errs = errs + 1;
                $display("LOI: pha (p_in=%0d, p_out=%0d): so tu = %0d, can %0d", pin, pout, wi, NWORDS);
            end
            if (o_err_range || o_err_proto) begin
                errs = errs + 1;
                $display("LOI: pha (p_in=%0d, p_out=%0d): co loi bat len (range=%b proto=%b) tren du lieu hop le",
                         pin, pout, o_err_range, o_err_proto);
            end
            if ((STRICT_NO_BUBBLE != 0) && (pout == 100) && (bubbles != 0)) begin
                errs = errs + 1;
                $display("LOI: pha (p_in=%0d, p_out=%0d): %0d chu ky trong o cong vao", pin, pout, bubbles);
            end
            $display("pha p_in=%0d%% p_out=%0d%%: %0d tu, %0d chu ky, %0d chu ky trong o cong vao",
                     pin, pout, wi, cyc, bubbles);
            @(negedge clk);
            run_en = 1'b0;
        end
    endtask

    //------------------------------------------------------------------------
    // Lái tay một beat: đặt dữ liệu ở cạnh xuống, giữ cho tới khi được nhận
    //------------------------------------------------------------------------
    task send_beat(input [11:0] x, input last, input [1:0] ds);
        begin
            @(negedge clk);
            man_valid = 1'b1;  man_data = x;  man_last = last;  man_dsel = ds;
            @(posedge clk);
            while (!o_coef_ready) @(posedge clk);   // o_coef_ready đọc ở đây là giá trị trước cạnh clock
        end
    endtask

    //------------------------------------------------------------------------
    // Test lỗi có định hướng
    //   kind 1: một hệ số = 3329          -> err_range = 1
    //   kind 2: last ở hệ số thứ 100      -> err_proto = 1
    //   kind 3: d_sel = 3                 -> err_proto = 1
    //   kind 4: đủ 256 hệ số nhưng thiếu last -> err_proto = 1
    //   Trong mọi trường hợp module không được treo.
    //------------------------------------------------------------------------
    task err_test(input integer kind);
        integer    i, nbeats, exp_words, exp_lasts;
        reg [11:0] x;
        reg        last;
        reg [1:0]  ds;
        reg        exp_range, exp_proto;
        reg        bad;
        begin
            @(negedge clk);
            run_en = 1'b0;  err_mode = 1'b1;  man_valid = 1'b0;
            arstn  = 1'b0;
            repeat (3) @(negedge clk);
            arstn  = 1'b1;
            repeat (2) @(negedge clk);
            ew_cnt = 0;  ew_last = 0;

            ds = 2'd2;  nbeats = 256;
            exp_range = 1'b0;  exp_proto = 1'b0;  exp_words = 80;  exp_lasts = 1;
            case (kind)
                1: begin exp_range = 1'b1; end
                2: begin nbeats = 100; exp_proto = 1'b1; exp_words = -1; end   // số từ không bắt buộc
                3: begin ds = 2'd3; exp_proto = 1'b1; end
                4: begin exp_proto = 1'b1; exp_lasts = 0; end
                default: ;
            endcase

            for (i = 0; i < nbeats; i = i + 1) begin
                x = (i * 37) % 3329;
                if ((kind == 1) && (i == 10)) x = 12'd3329;
                last = (i == nbeats - 1);
                if (kind == 4) last = 1'b0;
                send_beat(x, last, ds);
            end
            @(negedge clk);
            man_valid = 1'b0;
            repeat (400) @(posedge clk);      // chờ module xả hết

            bad = 1'b0;
            if (o_err_range !== exp_range) bad = 1'b1;
            if (o_err_proto !== exp_proto) bad = 1'b1;
            if ((exp_words >= 0) && (ew_cnt != exp_words)) bad = 1'b1;
            if (ew_last != exp_lasts) bad = 1'b1;
            if (bad) begin
                errs = errs + 1;
                $display("LOI test loi %0d: range=%b (can %b), proto=%b (can %b), %0d tu (can %0d), %0d tu last (can %0d)",
                         kind, o_err_range, exp_range, o_err_proto, exp_proto, ew_cnt, exp_words, ew_last, exp_lasts);
            end else begin
                $display("ok   test loi %0d: range=%b proto=%b, %0d tu, %0d tu last",
                         kind, o_err_range, o_err_proto, ew_cnt, ew_last);
            end
        end
    endtask

    localparam string VEC_DIR = "/home/minh-bui/Desktop/doan2/model/vec/";

    //------------------------------------------------------------------------
    // Trình tự chạy
    //------------------------------------------------------------------------
    initial begin
        errs = 0;  run_en = 1'b0;  err_mode = 1'b0;  arstn = 1'b0;
        p_in = 100;  p_out = 100;  bubbles = 0;  ew_cnt = 0;  ew_last = 0;

        $readmemh({VEC_DIR, "tb_coef.hex"}, coef_mem);
        $readmemh({VEC_DIR, "tb_dsel.hex"}, dsel_mem);
        $readmemh({VEC_DIR, "tb_word.hex"}, word_mem);
        $display("=== tb_mlkem_compress_enc: %0d da thuc, %0d he so, %0d tu ===", NPOLY, NCOEF, NWORDS);

        run_phase(100, 100);     // thông suốt
        run_phase(100,  50);     // phía sau nghẽn một nửa
        run_phase( 50, 100);     // phía trước ngắt quãng
        run_phase( 30,  30);     // cả hai phía nghẽn
        run_phase( 80,  20);     // phía sau rất chậm

        err_test(1);
        err_test(2);
        err_test(3);
        err_test(4);

        $display("----------------------------------------------");
        if (errs == 0) $display("PASS: khong co loi");
        else           $display("FAIL: %0d loi", errs);
        $display("----------------------------------------------");
        $finish;
    end

    // watchdog toàn cục
    initial begin
        #(CLK_PERIOD * 30000000);
        $display("FAIL: TIMEOUT toan cuc");
        $finish;
    end

endmodule