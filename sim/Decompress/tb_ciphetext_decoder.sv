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
  
endinterface

//-------------------------------------------
// Source Sequence Item 
//-------------------------------------------
class cd_src_txn;
  rand bit [31:0] data_in [];
  rand bit [1:0]  d_sel;
  rand bit        last_in [];
  
  rand int unsigned gap [];
  int stall_pct;
  int max_gap;
  bit done;
  
  int num;

  // TODO: constraint (vd: gioi han d_sel, last_in chi len 1 o tu cuoi...)
  
  constraint c_dsel {
    d_sel dist { 2'd0 := 10, 2'd1 := 10, 2'd2 := 10, 2'd3 := 1 };
  }
  
  constraint last_in_size {
    last_in.size() == data_in.size();  
  }
  
  constraint c_last {
    foreach (last_in[i])
      last_in[i] == (i == last_in.size() - 1);
  }

  constraint c_size {
    (d_sel == 2'd0) -> data_in.size() == 8;
    (d_sel == 2'd1) -> data_in.size() == 32;
    (d_sel == 2'd2) -> data_in.size() == 80;
    (d_sel == 2'd3) -> data_in.size() inside {8, 32, 80};   // TODO: truong hop loi, chon size theo y do test
    gap.size() == data_in.size();
  }
  
  constraint c_gap {
    foreach (gap[i]) {
      if (stall_pct == 0 || max_gap == 0)
        gap[i] == 0;
      else
        gap[i] dist { 0 := (100 - stall_pct), [1:max_gap] :/ stall_pct };
    }
  }

  function string sprint();
    string s = $sformatf("d_sel=%0d len=%0d", d_sel, data_in.size());
    foreach (data_in[i]) s = {s, $sformatf(" [%0d] gap=%0d w=%h", i, gap[i], data_in[i])};
    return s;
  endfunction
  
endclass


//-------------------------------------------
//Source Sequence 
//-------------------------------------------
class cd_sequence;
  cd_src_sequencer sqr;
  int i;

  int unsigned stall_pct = 0;
  int unsigned max_gap   = 4;
  int          d_sel_fixed = -1;    // -1: de solver chon theo dist

  function new(cd_src_sequencer sqr);
    this.sqr = sqr;
  endfunction

  virtual task start();
    cd_src_txn t;
    t = new();
    t.stall_pct = stall_pct;      // knob phai gan truoc randomize
    t.max_gap   = max_gap;
    if (!t.randomize() with { if (local::d_sel_fixed >= 0) d_sel == local::d_sel_fixed; })
      $fatal("Seq:: randomize failed");
    sqr.put_item(t);
    sqr.wait_done(t);               // goi cuoi da lai xong thi sequence moi xong
  endtask

  // TODO: task directed / class con ghi de start() cho kich ban khac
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
    forever begin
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
      vif.drv_cb.word_valid <= 1'b0;
      sqr.item_done(t);
    end
  endtask
  
endclass

//-------------------------------------------
//Source Monitor 
//-------------------------------------------


//-------------------------------------------
// Source Agent 
//-------------------------------------------
class cd_src_agent;
  virtual cd_if vif;
  bit is_active;
  
  cd_src_sequencer sqr;
  cd_src_driver drv;
  
  int depth;
  
  mailbox #(cd_src_txn) sqr2scb;
  
  function new(cd_if v, int depth);
    this.vif = v; 
    this.depth = depth;
  endfunction
  
  function build();
    sqr = new(depth);
    drv = new(vif, sqr);
  endfunction
  
  task run();
    fork
      drv.run;
    join_none
  endtask
  
endclass

//-------------------------------------------
// Sink Sequence Item
//-------------------------------------------
class cd_snk_txn;
  bit      [11:0] data_out [0:255];       // ket qua DUT (monitor dien sau nay)
  bit             err_proto[0:255];
  
  rand int unsigned gap[];
  int stall_pct;
  int max_gap;
  
  bit done;
  
  int num;
  
  constraint c_gap {
    foreach (gap[i]) {
      if (stall_pct == 0 || max_gap == 0)
        gap[i] == 0;
      else
        gap[i] dist { 0 := (100 - stall_pct), [1:max_gap] :/ stall_pct };
    }
  }

  // TODO: constraint (vd: gioi han d_sel, last_in chi len 1 o tu cuoi...)

  function string sprint();
    return $sformatf("data_out=%h err_proto=%0b",
                     data_out, err_proto);
  endfunction
  
endclass

//-------------------------------------------
//Sink Sequence 
//-------------------------------------------
class cd_snk_sequence;
  cd_snk_sequencer sqr;
  
  int unsigned stall_pct = 0;
  int unsigned max_gap   = 4;
  int          d_sel_fixed = -1;    // -1: de solver chon theo dist
  
  function new(cd_snk_sequencer sqr);
    this.sqr = sqr;
  endfunction

  task run_random();
    cd_snk_txn t;
    t = new();
    t.stall_pct = stall_pct;      // knob phai gan truoc randomize
    t.max_gap   = max_gap;
    if (!t.randomize())
      $fatal("Seq:: randomize failed");
    sqr.put_item(t);
    sqr.wait_done(t);               // goi cuoi da lai xong thi sequence moi xong
  endtask
  
  // TODO: them task directed (vd: run_directed()) neu can
  
endclass

//-------------------------------------------
//Sink Sequencer
//-------------------------------------------
class cd_snk_sequencer
  mailbox #(cd_snk_txn) sqr2drv_snk;
  
  function new(int depth = 2);      // depth >= 2: driver co san goi ke, khong ho giua 2 goi
    sqr2drv_snk = new(depth);
  endfunction

  // phia sequence
  task put_item(cd_src_txn t);
    sqr2drv_snk.put(t);            // day mailbox thi chan, sequence tu cham lai theo driver
  endtask

  task wait_done(cd_src_txn t);
    wait (t.done);                  // cho driver lai xong ca goi
  endtask

  // phia driver
  task get_item(output cd_src_txn t);
    sqr2drv_snk.get(t);
  endtask

  function void item_done(cd_src_txn t);
    t.done = 1'b1;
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

  function new(virtual cd_if v, mailbox #(cd_src_txn) m);
    vif = v; sqr2drv = m;
  endfunction

  task init();
    vif.drv_cb.coeff_ready <= 1'b0;
  endtask

  task run();
    cd_txn t;
    init();
    wait (vif.rst === 1'b1);          // rst active low, cho het reset
    forever begin
      sqr.get_item(t);
      i = 0;
      
      if (t.gap[0] != 0) begin
        vif.drv_cb.coeff_ready <= 1'b0;
        repeat (t.gap[0]) @(vif.drv_cb);
      end
      vif.drv_cb.coeff_ready <= 1'b1;
      
      while(i < t.data_out.size()) begin
        @(vif.drv_cb);
        if(t.gap[i] == 0)
          vir.drv_cb.coeff_ready <= 1'b1;
        else begin
          vif.drv_cb.coeff_valid <= 1'b0;
          repeat (t.gap[i]) @(vif.drv_cb);
          vir.drv_cb.coeff_ready <= 1'b1;
        end
        vif.drv_cb.word_valid <= 1'b0;
        no_txn++;
        i = i + 1;
      end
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
  
  function new(virtual cd_if vif);
    this.vif = vif;
  endfunction
  
  task run();
    cd_snk_mon t;
    t = new();
    forever begin
      i = 0;
      while(i < 256) begin
        @(vif.monc_cb);
        if(vif.mon_cb.coeff_ready && vif.mon_cb.coeff_valid) begin
          t.data_out[i] <= vif.mon_cb.data_out;
          t.err_porto[i] <= vif.mon_cb.err_porto;
          i++;
        end
      end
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
  
  function new(cd_if v, int depth);
    this.vif = v; 
    this.depth = depth;
  endfunction
  
  function build();
    sqr = new(depth);
    drv = new(vif, sqr);
  endfunction
  
  task run();
    fork
      drv.run;
    join_none
  endtask
  
endclass


//-------------------------------------------
//Environment
//-------------------------------------------
class cd_env;
  cd_generator gen;
  cd_driver    drv;
  
  mailbox #(cd_txn) gen2drv = new();

  function new(virtual cd_if vif);
    gen = new(gen2drv);
    drv = new(vif, gen2drv);
  endfunction

  task run();
    fork
      gen.run_random(); drv.run();
    join_none

    fork
      begin
        wait (drv.no_txn == gen.repeat_count);
      end
      begin
        #5000;
        $error("TIMEOUT: driven=%0d / %0d", drv.no_txn, gen.repeat_count);
      end
    join_any
    disable fork;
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
    cd_env env;
    rst = 0;
    env = new(cif);
    #20 rst = 1;
    env.run();
    $finish;
  end


endmodule