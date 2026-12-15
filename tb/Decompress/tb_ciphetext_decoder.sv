`timescale 1ns / 1ps


//-------------------------------------------
// Interface chinh
//-------------------------------------------
interface cd_if (input logic clk, input logic rst);
  logic        word_valid;
  logic        coeff_ready;
  logic [31:0] data_in;
  logic        last_in;
  logic [1:0]  d_sel;

  logic        coeff_valid;
  logic        word_ready;
  logic [11:0] data_out;
  logic        last_out;
  logic        err_proto;

  clocking drv_cb @(posedge clk);
    default input #1step output #1;
    output word_valid, coeff_ready, data_in, last_in, d_sel;
    input  coeff_valid, word_ready, data_out, last_out, err_proto;
  endclocking

  clocking mon_cb @(posedge clk);
    default input #1step;
    input word_valid, coeff_ready, data_in, last_in, d_sel,
          coeff_valid, word_ready, data_out, last_out, err_proto;
  endclocking

  // Protocol check
  // Luat 2 phia TB: valid da len thi giu nguyen data/last/d_sel cho toi khi duoc nhan
  a_src_stable: assert property (@(posedge clk) disable iff (!rst)
      (word_valid && !word_ready) |=> (word_valid && $stable(data_in) && $stable(last_in) && $stable(d_sel)))
    else $error("[SVA] source: word_valid/data_in/last_in/d_sel khong on dinh khi chua duoc nhan");

  // Luat 2 phia DUT: coeff_valid da len thi giu nguyen data_out/last_out cho toi khi coeff_ready
  a_snk_stable: assert property (@(posedge clk) disable iff (!rst)
      (coeff_valid && !coeff_ready) |=> (coeff_valid && $stable(data_out) && $stable(last_out)))
    else $error("[SVA] DUT: coeff_valid/data_out/last_out khong on dinh khi bi stall");

  // He so ra luon nam trong [0, 3328]
  a_coef_range: assert property (@(posedge clk) disable iff (!rst)
      coeff_valid |-> (data_out < 12'd3329))
    else $error("[SVA] DUT: data_out >= 3329");

  // Khong X tren valid/ready/err sau reset
  a_no_x: assert property (@(posedge clk) disable iff (!rst)
      !$isunknown({coeff_valid, word_ready, err_proto}))
    else $error("[SVA] DUT: X tren coeff_valid/word_ready/err_proto");

  // Luat 7: err_proto sticky, chi xoa bang reset
  a_err_sticky: assert property (@(posedge clk) disable iff (!rst)
      err_proto |=> err_proto)
    else $error("[SVA] DUT: err_proto khong sticky");


endinterface

//-------------------------------------------
// Source Sequence Item 
//-------------------------------------------
class cd_src_txn;
  bit [31:0] data_in [];
  bit [1:0]  d_sel;
  bit        last_in [];
  
  int unsigned gap [];            // Khoang cach giua cac word
  int stall_pct;                  // Tan suat khoang cach
  int max_gap;                    // Khoang cach toi da
  int err_mode;                   // 0: hop le | 1: d_sel = 3 | 2: last som (giua da thuc)
  bit done;
  
  int num;                        // Monitor: so word da duoc DUT nhan
  bit is_err;                     // Monitor: d_sel = 3 hoac last sai vi tri
  time t_first;                   // Monitor: thoi diem beat dau tien
  bit [11:0] exp_coef [0:255];    // Scoreboard: ket qua mong doi

  // [XSIM-FIX] XOA 4 constraint c_dsel, last_in_size, c_last, c_size (nguyen nhan crash xelab).
  function void do_random(int fx_dsel = -1);
    int n;
    if (err_mode == 1)      d_sel = 2'd3;
    else if (fx_dsel >= 0)  d_sel = fx_dsel;
    else                    d_sel = $urandom_range(2, 0);

    case (d_sel)
      2'd0:    n = 8;
      2'd1:    n = 32;
      2'd2:    n = 80;
      default: begin                       // d_sel = 3: truong hop loi, chon size ngau nhien trong {8,32,80}
        case ($urandom_range(2, 0))
          0: n = 8;
          1: n = 32;
          default: n = 80;
        endcase
      end
    endcase

    data_in = new[n];
    last_in = new[n];
    gap     = new[n];
    for (int i = 0; i < n; i++) begin
      data_in[i] = $urandom();
      last_in[i] = (i == n - 1);
    end
    gen_gap();
    if (err_mode == 2 && n > 1)            // err_mode 2: chen 1 last som o vi tri khong phai phan tu cuoi
      last_in[$urandom_range(n - 2, 0)] = 1'b1;
  endfunction
  
  function void gen_gap();
    foreach (gap[i]) begin
      if (stall_pct != 0 && max_gap != 0 && $urandom_range(99, 0) < stall_pct)
        gap[i] = $urandom_range(max_gap, 1);
      else
        gap[i] = 0;
    end
  endfunction

  function int exp_words();
    case (d_sel)
      2'd0:    return 8;
      2'd1:    return 32;
      2'd2:    return 80;
      default: return 0;
    endcase
  endfunction

  function string sprint();
    string s = $sformatf("d_sel=%0d len=%0d", d_sel, data_in.size());
    foreach (data_in[i]) s = {s, $sformatf(" [%0d] gap=%0d w=%h", i, gap[i], data_in[i])};
    return s;
  endfunction
  
endclass

//-------------------------------------------
//Source Sequence 
//-------------------------------------------
typedef class cd_src_sequencer;   // Forward Decleration

class cd_sequence;
  cd_src_sequencer sqr;
  int i;

  int unsigned stall_pct = 0;
  int unsigned max_gap   = 4;
  int          d_sel_fixed = -1;    // -1: chon d_sel ngau nhien trong {0,1,2}
  int          err_mode    = 0;     // 0: hop le | 1: d_sel = 3 | 2: last som

  function new(cd_src_sequencer sqr);
    this.sqr = sqr;
  endfunction

  // Gen transaction
  function cd_src_txn gen_txn();
    cd_src_txn t;
    int fx;
    fx = d_sel_fixed;           
    t = new();
    t.stall_pct = stall_pct;     
    t.max_gap   = max_gap;
    t.err_mode  = err_mode;
    t.do_random(fx);
    return t;
  endfunction

  virtual task start();
    cd_src_txn t;
    t = gen_txn();
    sqr.put_item(t);
    sqr.wait_done(t);               // goi cuoi da lai xong thi sequence moi xong
  endtask

  // Day n goi lien tiep roi moi cho goi cuoi (de co back-to-back, khong bubble giua 2 goi)
  virtual task start_n(int n);
    cd_src_txn t, last_t;
    for (int k = 0; k < n; k++) begin
      t = gen_txn();
      sqr.put_item(t);
      last_t = t;
    end
    if (last_t != null) sqr.wait_done(last_t);
  endtask

  // task directed / class con ghi de start() cho kich ban khac
endclass

//-------------------------------------------
//Source Sequencer
//-------------------------------------------
class cd_src_sequencer;
  mailbox #(cd_src_txn) sqr2drv_src;
  event done_ev;                

  function new(int depth = 2);      // depth >= 2: driver co san goi ke, khong ho giua 2 goi
    sqr2drv_src = new(depth);
  endfunction

  // Sequence
  task put_item(cd_src_txn t);
    sqr2drv_src.put(t);            // Day mailbox thi chan, sequence tu cham lai theo driver
  endtask

  task wait_done(cd_src_txn t);
    while (!t.done) @(done_ev);     // Cho driver lai xong ca goi (dung event thay cho wait)
  endtask

  // Driver
  task get_item(output cd_src_txn t);
    sqr2drv_src.get(t);
  endtask

  function void item_done(cd_src_txn t);
    t.done = 1'b1;
    -> done_ev;
  endfunction
  
endclass

//-------------------------------------------
//Source Driver
//-------------------------------------------
class cd_src_driver;
  virtual cd_if vif;
  cd_src_sequencer sqr;
  int no_txn;
  int i;

  function new(virtual cd_if v, cd_src_sequencer sqr);   
    vif = v; this.sqr = sqr;
  endfunction

  task init();
    vif.drv_cb.word_valid  <= 1'b0;
    vif.drv_cb.data_in     <= '0;
    vif.drv_cb.last_in     <= 1'b0;
    vif.drv_cb.d_sel       <= '0;
  endtask
  
  task drive_word(cd_src_txn t, int idx);
    vif.drv_cb.data_in    <= t.data_in[idx];
    vif.drv_cb.last_in    <= t.last_in[idx];
    vif.drv_cb.d_sel      <= t.d_sel;
    vif.drv_cb.word_valid <= 1'b1;
  endtask

  task run();
    cd_src_txn t;
    init();
    wait (vif.rst === 1'b1);          // rst active low, cho het reset
    @(vif.drv_cb);               
    forever begin
      if (sqr.sqr2drv_src.num() == 0) begin
        vif.drv_cb.word_valid <= 1'b0;
        sqr.get_item(t);
        @(vif.drv_cb);
      end
      else
        sqr.get_item(t);
      i = 0;
      
      if (t.gap[0] != 0) begin
        vif.drv_cb.word_valid <= 1'b0;
        repeat (t.gap[0]) @(vif.drv_cb);
      end
      drive_word(t, 0);
      
      while(i < t.data_in.size() - 1) begin 
        @(vif.drv_cb);
        if (vif.drv_cb.word_ready) begin
          i = i + 1;
          if(t.gap[i] == 0)
            drive_word(t, i);
          else begin
            vif.drv_cb.word_valid <= 1'b0;
            repeat (t.gap[i]) @(vif.drv_cb);
            drive_word(t, i);
          end
        end
      end
      do @(vif.drv_cb); while (!vif.drv_cb.word_ready);
      no_txn++;                     
      sqr.item_done(t);
    end
  endtask
  
endclass

//-------------------------------------------
//Source Monitor 
//-------------------------------------------
class cd_src_monitor;
  mailbox #(cd_src_txn) mon2scb;
  virtual cd_if vif;
  bit [31:0] words [$];

  function new(virtual cd_if vif, mailbox #(cd_src_txn) mon2scb);
    this.vif = vif;
    this.mon2scb = mon2scb;
  endfunction

  // gom cac beat (word_valid && word_ready) den khi gap last_in thanh 1 da thuc
  task run();
    cd_src_txn t;
    bit end_poly;
    forever begin
      t = new();
      words.delete();
      end_poly = 0;
      while (!end_poly) begin
        @(vif.mon_cb);
        if (vif.mon_cb.word_valid && vif.mon_cb.word_ready) begin
          if (words.size() == 0) begin
            t.d_sel   = vif.mon_cb.d_sel;       // d_sel lay mau o beat dau 
            t.t_first = $time;
          end
          else if (vif.mon_cb.d_sel !== t.d_sel)
            $error("[SRC_MON] d_sel doi giua da thuc (loi TB)");  // d_sel bi doi giua da thuc
          words.push_back(vif.mon_cb.data_in);
          end_poly = vif.mon_cb.last_in;
        end
      end
      t.data_in = new[words.size()];
      foreach (words[k]) t.data_in[k] = words[k];
      t.num    = words.size();
      t.is_err = (t.d_sel == 2'd3) || (t.num != t.exp_words());
      mon2scb.put(t);
    end
  endtask

endclass

//-------------------------------------------
// Source Agent 
//-------------------------------------------
class cd_src_agent;
  virtual cd_if vif;
  bit is_active;
  
  cd_src_sequencer sqr;
  cd_src_driver drv;
  cd_src_monitor mon;             
  
  int depth;
  
  mailbox #(cd_src_txn) mon2scb;  
  
  function new(virtual cd_if v, int depth, mailbox #(cd_src_txn) mon2scb);   
    this.vif = v; 
    this.depth = depth;
    this.mon2scb = mon2scb;
  endfunction
  
  function void build(); 
    sqr = new(depth);
    drv = new(vif, sqr);
    mon = new(vif, mon2scb);
  endfunction
  
  task run();
    fork
      drv.run();
      mon.run();
    join_none
  endtask
  
endclass

//-------------------------------------------
// Sink Sequence Item
//-------------------------------------------

//   Monitor cung dung lai class nay de luu 1 da thuc he so doc duoc tu DUT
class cd_snk_txn;
  bit      [11:0] data_out [0:255];       // Monitor: ket qua DUT
  bit             err_proto[0:255];       // Monitor: err_proto tai tung beat
  
  int unsigned gap[];                     // [XSIM-FIX] bo "rand" (truoc day: rand int unsigned gap[];)
  int stall_pct;
  int max_gap;
  
  bit done;
  
  int num;                                // Monitor: so he so doc duoc
  
  // [XSIM-FIX] XOA constraint c_size { gap.size() == 256; } (xsim de crash voi rand dynamic array).
  function void do_random();
    gap = new[256];
    gen_gap();
  endfunction
  
  function void gen_gap();
    foreach (gap[i]) begin
      if (stall_pct != 0 && max_gap != 0 && $urandom_range(99, 0) < stall_pct)
        gap[i] = $urandom_range(max_gap, 1);
      else
        gap[i] = 0;
    end
  endfunction

  function string sprint();
    string s = $sformatf("num=%0d", num);
    for (int k = 0; k < num; k++) s = {s, $sformatf(" [%0d]=%0d e=%0b", k, data_out[k], err_proto[k])};
    return s;
  endfunction
  
endclass

//-------------------------------------------
//Sink Sequence 
//-------------------------------------------
typedef class cd_snk_sequencer;   // Forward Decleration

class cd_snk_sequence;
  cd_snk_sequencer sqr;
  
  int unsigned stall_pct = 0;
  int unsigned max_gap   = 4;
  
  function new(cd_snk_sequencer sqr);
    this.sqr = sqr;
  endfunction

  function cd_snk_txn gen_txn();
    cd_snk_txn t;
    t = new();
    t.stall_pct = stall_pct;     
    t.max_gap   = max_gap;
    t.do_random();
    return t;
  endfunction

  task run_random();
    cd_snk_txn t;
    t = gen_txn();
    sqr.put_item(t);
    sqr.wait_done(t);               // goi cuoi da lai xong thi sequence moi xong
  endtask

  // chay nen: day pattern lien tuc (mailbox day thi tu cham lai). Dung cho test thuong,
  //    vi ready khong gan voi ranh gioi goi, va phase loi co the khien DUT khong xuat du 256 he so
  task run_forever();
    cd_snk_txn t;
    forever begin
      t = gen_txn();
      sqr.put_item(t);
    end
  endtask
  
  // them task directed (vd: run_directed()) neu can
  
endclass

//-------------------------------------------
//Sink Sequencer
//-------------------------------------------
class cd_snk_sequencer;          
  mailbox #(cd_snk_txn) sqr2drv_snk;
  event done_ev;                 
  
  function new(int depth = 1);    // depth nho de doi stall_pct giua cac phase co hieu luc nhanh
    sqr2drv_snk = new(depth);
  endfunction

  // Sequence
  task put_item(cd_snk_txn t);    
    sqr2drv_snk.put(t);            // day mailbox thi chan, sequence tu cham lai theo driver
  endtask

  task wait_done(cd_snk_txn t);
    while (!t.done) @(done_ev);     // cho driver lai xong ca goi (dung event thay cho wait)
  endtask

  // Driver
  task get_item(output cd_snk_txn t);
    sqr2drv_snk.get(t);
  endtask

  function void item_done(cd_snk_txn t);
    t.done = 1'b1;
    -> done_ev;
  endfunction
endclass

//-------------------------------------------
//Sink Driver
//-------------------------------------------
class cd_snk_driver;
  virtual cd_if vif;
  cd_snk_sequencer sqr;
  int no_txn;
  int i;

  function new(virtual cd_if v, cd_snk_sequencer sqr); 
    vif = v; this.sqr = sqr;
  endfunction

  task init();
    vif.drv_cb.coeff_ready <= 1'b0;
  endtask

  task run();
    cd_snk_txn t;                   
    init();
    wait (vif.rst === 1'b1);         
    @(vif.drv_cb);
    forever begin
      sqr.get_item(t);
      
      for (i = 0; i < t.gap.size(); i++) begin
        if (t.gap[i] != 0) begin
          vif.drv_cb.coeff_ready <= 1'b0;
          repeat (t.gap[i]) @(vif.drv_cb);
        end
        vif.drv_cb.coeff_ready <= 1'b1;
        // coeff_valid doc o day la gia tri ngay truoc canh clock, ready da = 1 -> beat da truyen
        do @(vif.drv_cb); while (!vif.drv_cb.coeff_valid);
      end
      no_txn++;
      sqr.item_done(t);
    end
  endtask
  
endclass


//-------------------------------------------
//Sink Monitor 
//-------------------------------------------
class cd_snk_monitor;
  mailbox #(cd_snk_txn) mon2scb;
  virtual cd_if vif;
  int i;
  bit  err_seen;                  
  time err_time;                 
  
  function new(virtual cd_if vif, mailbox #(cd_snk_txn) mon2scb);   
    this.vif = vif;
    this.mon2scb = mon2scb;
  endfunction
  
  task run();
    cd_snk_txn t;                   
    bit end_poly;
    forever begin
      t = new();                
      i = 0;
      end_poly = 0;
      while(!end_poly) begin
        @(vif.mon_cb);         
        if (vif.mon_cb.err_proto && !err_seen) begin
          err_seen = 1;
          err_time = $time;
        end
        if(vif.mon_cb.coeff_ready && vif.mon_cb.coeff_valid) begin
          t.data_out[i]  = vif.mon_cb.data_out;     
          t.err_proto[i] = vif.mon_cb.err_proto;    
          i++;
          // chot goi theo last_out (hoac du 256 de khong treo neu DUT quen last_out)
          end_poly = vif.mon_cb.last_out || (i == 256);
          if (i == 256 && !vif.mon_cb.last_out)
            $error("[SNK_MON] du 256 he so nhung chua thay last_out");
        end
      end
      t.num = i;
      mon2scb.put(t);
    end
  endtask
  
endclass


//-------------------------------------------
// Sink Agent 
//-------------------------------------------
class cd_snk_agent;
  virtual cd_if vif;
  bit is_active;
  
  cd_snk_sequencer sqr;
  cd_snk_driver drv;
  cd_snk_monitor mon;             
  
  int depth;
  
  mailbox #(cd_snk_txn) mon2scb;
  
  function new(virtual cd_if v, int depth, mailbox #(cd_snk_txn) mon2scb);  
    this.vif = v; 
    this.depth = depth;
    this.mon2scb = mon2scb;
  endfunction
  
  function void build();
    sqr = new(depth);
    drv = new(vif, sqr);
    mon = new(vif, mon2scb);
  endfunction
  
  task run();
    fork
      drv.run();
      mon.run();
    join_none
  endtask
  
endclass

//-------------------------------------------
// Scoreboard
//-------------------------------------------
//   - Da thuc hop le: tinh Decompress_d tu cac word DUT da nhan, so voi 256 he so ra
//   - Da thuc loi (d_sel = 3 / last sai): chi kiem err_proto, khong so du lieu
//     (spec khong quy dinh dau ra sau loi) -> chay phase loi tach rieng, sau khi phase hop le da xa het

class cd_scoreboard;
  mailbox #(cd_src_txn) src2scb;
  mailbox #(cd_snk_txn) snk2scb;
  mailbox #(cd_src_txn) exp_mb = new();
  cd_snk_monitor snk_mon;

  int  n_src, n_src_good, n_src_err, n_cmp, n_err;
  bit  saw_err_poly;
  time t_first_err;

  function new(mailbox #(cd_src_txn) src2scb, mailbox #(cd_snk_txn) snk2scb, cd_snk_monitor snk_mon);
    this.src2scb = src2scb;
    this.snk2scb = snk2scb;
    this.snk_mon = snk_mon;
    selftest();
  endfunction

  // Reference model: Decompress_d(y) = round(q*y / 2^d) = (q*y + 2^(d-1)) >> d
  function void ref_model(cd_src_txn t);
    int d;
    int j;
    int unsigned y;
    d = (t.d_sel == 2'd0) ? 1 : (t.d_sel == 2'd1) ? 4 : 10;
    for (int k = 0; k < 256; k++) begin
      y = 0;
      for (int b = 0; b < d; b++) begin
        j = k * d + b;
        y[b] = t.data_in[j / 32][j % 32];
      end
      t.exp_coef[k] = (3329 * y + (1 << (d - 1))) >> d;
    end
  endfunction

  // Kiem tra chinh model bang vector trong spec muc 5 (byte 8D / 21 43 / 01 08 30 00 01)
  function void chk(string nm, int got, int exp);
    if (got !== exp) begin
      $error("[SCB] selftest %s: got=%0d exp=%0d", nm, got, exp);
      n_err++;
    end
  endfunction

  function void selftest();
    cd_src_txn t;
    int e1 [8]  = '{1665, 0, 1665, 1665, 0, 0, 0, 1665};
    int e4 [4]  = '{208, 416, 624, 832};
    int e10 [4] = '{3, 7, 10, 13};

    t = new(); t.d_sel = 2'd0; t.data_in = new[8];
    t.data_in[0] = 32'h0000008D;
    ref_model(t);
    for (int k = 0; k < 8; k++) chk($sformatf("d1[%0d]", k), t.exp_coef[k], e1[k]);

    t = new(); t.d_sel = 2'd1; t.data_in = new[32];
    t.data_in[0] = 32'h00004321;
    ref_model(t);
    for (int k = 0; k < 4; k++) chk($sformatf("d4[%0d]", k), t.exp_coef[k], e4[k]);

    t = new(); t.d_sel = 2'd2; t.data_in = new[80];
    t.data_in[0] = 32'h00300801;
    t.data_in[1] = 32'h00000001;
    ref_model(t);
    for (int k = 0; k < 4; k++) chk($sformatf("d10[%0d]", k), t.exp_coef[k], e10[k]);
  endfunction

  task run();
    fork
      src_loop();
      snk_loop();
    join_none
  endtask

  // nhan da thuc tu source monitor, tinh ket qua mong doi
  task src_loop();
    cd_src_txn t;
    forever begin
      src2scb.get(t);
      n_src++;
      if (t.is_err) begin
        n_src_err++;
        if (!saw_err_poly) begin
          saw_err_poly = 1;
          t_first_err  = t.t_first;
        end
      end
      else begin
        ref_model(t);
        exp_mb.put(t);
        n_src_good++;
      end
    end
  endtask

  // nhan da thuc tu sink monitor, so voi ket qua mong doi
  task snk_loop();
    cd_snk_txn s;
    cd_src_txn e;
    int mism, spur;
    forever begin
      snk2scb.get(s);
      if (saw_err_poly) continue;           // sau loi dau ra chua duoc dinh nghia
      exp_mb.get(e);
      mism = 0;
      spur = 0;
      if (s.num != 256) begin
        $error("[SCB] da thuc #%0d: nhan %0d he so (can 256), last_out sai vi tri", n_cmp, s.num);
        n_err++;
      end
      else begin
        foreach (s.data_out[k]) begin
          if (s.data_out[k] !== e.exp_coef[k]) begin
            if (mism < 8)
              $error("[SCB] da thuc #%0d (d_sel=%0d) he so %0d: DUT=%0d, exp=%0d",
                     n_cmp, e.d_sel, k, s.data_out[k], e.exp_coef[k]);
            mism++;
          end
          if (s.err_proto[k]) spur++;
        end
        if (mism != 0) n_err++;
        if (spur != 0) begin
          $error("[SCB] da thuc #%0d: err_proto = 1 o %0d beat trong khi chua co loi", n_cmp, spur);
          n_err++;
        end
      end
      n_cmp++;
    end
  endtask

  function void report();
    if (saw_err_poly && !snk_mon.err_seen) begin
      $error("[SCB] da gui da thuc loi nhung err_proto khong len");
      n_err++;
    end
    if (snk_mon.err_seen && !saw_err_poly) begin
      $error("[SCB] err_proto len @%0t trong khi chua co da thuc loi nao", snk_mon.err_time);
      n_err++;
    end
    if (snk_mon.err_seen && saw_err_poly && snk_mon.err_time < t_first_err) begin
      $error("[SCB] err_proto len @%0t som hon beat loi dau tien @%0t", snk_mon.err_time, t_first_err);
      n_err++;
    end
    if (n_cmp != n_src_good) begin
      $error("[SCB] DUT nhan %0d da thuc hop le nhung chi tra %0d", n_src_good, n_cmp);
      n_err++;
    end
    $display("--------------------------------------------------");
    $display("SCB: src polys=%0d (good=%0d err=%0d), compared=%0d, errors=%0d",
             n_src, n_src_good, n_src_err, n_cmp, n_err);
    if (n_err == 0) $display("*** TEST PASSED ***");
    else            $display("*** TEST FAILED ***");
    $display("--------------------------------------------------");
  endfunction

endclass


//-------------------------------------------
//Environment
//-------------------------------------------
class cd_env;
  virtual cd_if vif;
  cd_src_agent  src_agent;
  cd_snk_agent  snk_agent;
  cd_snk_sequence snk_seq;
  cd_scoreboard scb;
  
  mailbox #(cd_src_txn) src_mon2scb = new();
  mailbox #(cd_snk_txn) snk_mon2scb = new();

  function new(virtual cd_if vif);
    this.vif = vif;
    src_agent = new(vif, 2, src_mon2scb);
    snk_agent = new(vif, 1, snk_mon2scb);
    src_agent.build();
    snk_agent.build();
    snk_seq = new(snk_agent.sqr);
    scb = new(src_mon2scb, snk_mon2scb, snk_agent.mon);
  endfunction

  task run();
    src_agent.run();
    snk_agent.run();
    fork
      snk_seq.run_forever();
    join_none
    scb.run();
  endtask

  // Cho scoreboard so xong n_good_total da thuc (tich luy), co timeout theo chu ky clock
  task wait_done(int n_good_total, int timeout_cycles);
    int c;
    c = 0;
    while (scb.n_cmp < n_good_total && c < timeout_cycles) begin
      @(posedge vif.clk);
      c++;
    end
    if (scb.n_cmp < n_good_total) begin
      $error("TIMEOUT: compared=%0d / %0d sau %0d chu ky", scb.n_cmp, n_good_total, timeout_cycles);
      scb.n_err++;
    end
    repeat (20) @(posedge vif.clk);
  endtask

  task wait_idle(int cycles);
    repeat (cycles) @(posedge vif.clk);
  endtask
endclass


//-------------------------------------------
// Test
//-------------------------------------------
class cd_test;
  cd_env env;
  virtual cd_if vif;
  int n_good_total;

  function new(cd_env env, virtual cd_if vif);
    this.env = env;
    this.vif = vif;
  endfunction

  task run_phase(string name, int n, int src_stall, int src_gap,
                 int snk_stall, int snk_gap, int dsel, int err_mode);
    cd_sequence seq;
    int tmo;
    $display("[%0t] ---- %s: n=%0d src_stall=%0d%% snk_stall=%0d%% d_sel=%0d err_mode=%0d",
             $time, name, n, src_stall, snk_stall, dsel, err_mode);
    env.snk_seq.stall_pct = snk_stall;
    env.snk_seq.max_gap   = snk_gap;
    seq = new(env.src_agent.sqr);
    seq.stall_pct   = src_stall;
    seq.max_gap     = src_gap;
    seq.d_sel_fixed = dsel;
    seq.err_mode    = err_mode;
    seq.start_n(n);
    if (err_mode == 0) begin
      n_good_total += n;
      tmo = 3000 + n * 256 * (snk_gap + 2) * 2 + n * 80 * (src_gap + 2) * 2;
      env.wait_done(n_good_total, tmo);
    end
    else
      env.wait_idle(300);
  endtask

  task run();
    string name;
    name = "all";
    if (!$value$plusargs("TEST=%s", name)) name = "all";  

    if (name == "all" || name == "smoke") begin
      run_phase("smoke_d1",  2, 0, 0, 0, 0, 0, 0);
      run_phase("smoke_d4",  2, 0, 0, 0, 0, 1, 0);
      run_phase("smoke_d10", 2, 0, 0, 0, 0, 2, 0);
    end
    if (name == "all" || name == "b2b")
      run_phase("back_to_back", 12, 0, 0, 0, 0, -1, 0);
    if (name == "all" || name == "stress")
      run_phase("stress", 20, 30, 4, 40, 4, -1, 0);
    if (name == "all" || name == "slow_snk")
      run_phase("slow_snk", 5, 0, 0, 80, 8, -1, 0);
    if (name == "all" || name == "err") begin
      // PHAI chay cuoi: err_proto sticky, chi xoa bang reset
      run_phase("err_dsel3",      2, 0, 0, 0, 0, -1, 1);
      run_phase("err_early_last", 2, 0, 0, 0, 0, -1, 2);
    end
  endtask
endclass


//-------------------------------------------
// Top
//-------------------------------------------
module tb_ciphertext_decoder;

  logic clk;
  logic rst;                       // active low

  initial clk = 0;
  always #5 clk = ~clk;

  cd_if cif (clk, rst);

  ciphertext_decoder dut (
    .clk         (clk),
    .rst         (rst),
    .word_valid  (cif.word_valid),
    .coeff_ready (cif.coeff_ready),
    .data_in     (cif.data_in),
    .last_in     (cif.last_in),
    .d_sel       (cif.d_sel),
    .coeff_valid (cif.coeff_valid),
    .word_ready  (cif.word_ready),
    .data_out    (cif.data_out),
    .last_out    (cif.last_out),
    .err_proto   (cif.err_proto)
  );

  initial begin
    #20ms;
    $fatal(1, "GLOBAL TIMEOUT");
  end

  initial begin
    cd_env  env;
    cd_test test;
    rst = 0;
    env = new(cif);
    env.run();                  
    #20 rst = 1;
    test = new(env, cif);
    test.run();
    env.scb.report();
    $finish;
  end


endmodule
