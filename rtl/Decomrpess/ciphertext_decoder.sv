`timescale 1ns / 1ps

module ciphertext_decoder(
  input logic clk,
  input logic rst,
  input logic word_valid,
  input logic coeff_ready,
  input logic [31:0] data_in,
  input logic last_in,
  input logic [1:0] d_sel,
  
  output logic coeff_valid,
  output logic word_ready,
  output logic [11:0] data_out,
  output logic last_out,
  output logic err_proto
);

  logic [3:0] d_reg;
  logic d_sel_err;
  
  logic last_in_err;
  
  assign err_proto = d_sel_err | last_in_err;
  
  always_comb begin 
    d_sel_err = 0;
    d_reg = 1;
    case(d_sel)
      0: d_reg = 1;
      1: d_reg = 4;
      2: d_reg = 10;
      3: d_sel_err = 1;
      default: d_reg = 1;
    endcase
  end
  
  logic [3:0] d_out;
  logic ld_d_out;
  always_ff @(posedge clk) begin
    if (!rst) begin
      d_out <= 0;
    end
    else if(ld_d_out) begin
      d_out <= d_reg;
    end
  end
  
  logic [9:0] data_in_decompress;
  logic [11:0] data_out_decompress;
  decompress u_decompress (.data_in (data_in_decompress), .d (d_out), .data_out(data_out_decompress));
  
  assign data_out = data_out_decompress;
  
  logic [63:0] shift_reg;
  logic [8:0] shift_count;
  logic shift_in;
  logic shift_out;
  logic [9:0]shift_data_out;
  //Shift Register
  always_ff @(posedge clk) begin
    if(!rst) begin
      shift_reg <= 0;
      shift_count <= 0;
    end
    else if(shift_in && shift_out) begin
      shift_reg <= (shift_reg | (64'(data_in) << shift_count)) >> d_out;
      shift_count <= shift_count + 32 - d_out;
    end
    else if(shift_in) begin
      shift_reg <= shift_reg | (data_in << shift_count) ;
      shift_count <= shift_count + 32;
      incr_word_count <= 1;
    end
    else if(shift_out) begin
       shift_reg <= shift_reg >> d_out;
       shift_count <= shift_count - d_out;
       incr_coef_count <= 1;
    end
  end
  
  
  always_comb begin
    case(d_out)
      1: shift_data_out = {9'b0, shift_reg[0]};
      4: shift_data_out = {9'b0, shift_reg[3:0]};
      10: shift_data_out = {9'b0, shift_reg[9:0]};
      default: shift_data_out = 10'b0;
    endcase
  end 
  
  assign data_in_decompress = shift_data_out;
  
  always_comb begin
    if(shift_count <= 32)
      word_ready = 1;
    else  
      word_ready = 0;
    if(shift_count > d_out)
      coeff_valid = 1;
    else
      coeff_valid = 0;
  end
  
  assign shift_in = word_ready & word_valid;
  assign shift_out = coeff_ready & coeff_valid;
  
  logic [6:0] word_max;
  always_comb begin
    case(d_reg)
      1: word_max = 8;
      4: word_max = 32;
      10: word_max = 80;
    endcase
  end
  
  logic [6:0] word_count;
  logic incr_word_count;
  //Word Count
  always_ff @(posedge clk) begin
    if (!rst) begin
      word_count <= 0;
    end
    else if (incr_word_count) begin
      if(word_count == word_max)
        word_count <= 1;
      else
        word_count <= word_count + 1;
    end
    
  end
  
  logic [9:0] coef_count;
  logic incr_coef_count;
  //Coef Count
  always_ff @(posedge clk) begin
    if (!rst) begin
      coef_count <= 0;
    end
    else if (incr_coef_count) begin
      if(coef_count == 256)
        coef_count <= 1;
      else
        coef_count <= coef_count + 1;
    end
  end
  
  assign last_out = (coef_count == 256) ? 1 : 0;
  
  always_comb begin
    last_in_err = 0;
    if(word_ready & word_valid) begin
      if(last_in != (word_count == word_max - 1   ))
        last_in_err = 1;
    end
  end
  
  always_comb begin
    if (coef_count == 256) begin
      ld_d_out = 1;
    end
  end
  
endmodule
