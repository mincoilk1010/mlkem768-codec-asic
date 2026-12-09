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

  logic shift_in;
  logic shift_out;
  logic last_pop;
  logic last_word_beat;
  logic first;
  logic out_active;
  logic d_pending;
  logic [3:0] d;
  logic [3:0] d_in_cur;
  logic [3:0] d_reg_temp;
  logic [3:0] d_out;
  logic [6:0] word_max;
  logic [6:0] word_count;
  logic [7:0] coef_count;
  logic d_sel_err;
  logic last_in_err;
  
  always_comb begin 
    d_sel_err = 0;
    d = 1;
    case(d_sel)
      0: d = 1;
      1: d = 4;
      2: d = 10;
      3: d_sel_err = 1;
      default: d = 1;
    endcase
  end
  
  assign d_in_cur = first ? d : d_reg_temp;
  assign last_word_beat = shift_in && (word_count == word_max - 1);
  assign last_pop = shift_out && (coef_count == 255);
  
  //D Register
  always_ff @(posedge clk) begin
    if (!rst) begin
      first <= 1;
      out_active <= 0;
      d_pending <= 0;
      d_reg_temp <= 0;
      d_out <= 0;
    end
    else begin
      if(last_word_beat)
        first <= 1;
      else if(shift_in)
        first <= 0;
      
      if(shift_in && first)
        d_reg_temp <= d;
      
      if(last_pop) begin
        if(d_pending) begin
          d_out <= d_reg_temp;
          d_pending <= 0;
        end
        else if(shift_in && first)
          d_out <= d;
        else
          out_active <= 0;
      end
      else if(shift_in && first) begin
        if(!out_active) begin
          d_out <= d;
          out_active <= 1;
        end
        else
          d_pending <= 1;
      end
    end
  end
  
  logic [9:0] data_in_decompress;
  logic [11:0] data_out_decompress;
  decompress u_decompress (.data_in (data_in_decompress), .d (d_out), .data_out(data_out_decompress));
  
  assign data_out = data_out_decompress;
  
  logic [63:0] shift_reg;
  logic [8:0] shift_count;
  logic [9:0] shift_data_out;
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
      shift_reg <= shift_reg | (64'(data_in) << shift_count);
      shift_count <= shift_count + 32;
    end
    else if(shift_out) begin
      shift_reg <= shift_reg >> d_out;
      shift_count <= shift_count - d_out;
    end
  end
  
  always_comb begin
    case(d_out)
      1: shift_data_out = {9'b0, shift_reg[0]};
      4: shift_data_out = {6'b0, shift_reg[3:0]};
      10: shift_data_out = shift_reg[9:0];
      default: shift_data_out = 10'b0;
    endcase
  end 
  
  assign data_in_decompress = shift_data_out;
  
  always_comb begin
    if(shift_count <= 32)
      word_ready = 1;
    else  
      word_ready = 0;
    if(out_active && shift_count >= d_out)
      coeff_valid = 1;
    else
      coeff_valid = 0;
  end
  
  assign shift_in = word_ready & word_valid;
  assign shift_out = coeff_ready & coeff_valid;
  
  always_comb begin
    word_max = 8;
    case(d_in_cur)
      1: word_max = 8;
      4: word_max = 32;
      10: word_max = 80;
      default: word_max = 8;
    endcase
  end
  
  //Word Count
  always_ff @(posedge clk) begin
    if (!rst) begin
      word_count <= 0;
    end
    else if (shift_in) begin
      if(word_count == word_max - 1)
        word_count <= 0;
      else
        word_count <= word_count + 1;
    end
  end
  
  //Coef Count
  always_ff @(posedge clk) begin
    if (!rst) begin
      coef_count <= 0;
    end
    else if (shift_out) begin
      if(coef_count == 255)
        coef_count <= 0;
      else
        coef_count <= coef_count + 1;
    end
  end
  
  assign last_out = coeff_valid && (coef_count == 255);
  
  always_comb begin
    last_in_err = 0;
    if(shift_in) begin
      if(last_in != (word_count == word_max - 1))
        last_in_err = 1;
    end
  end
  
  //Error
  always_ff @(posedge clk) begin
    if (!rst) begin
      err_proto <= 0;
    end
    else if (last_in_err || (shift_in && first && d_sel_err)) begin
      err_proto <= 1;
    end
  end
  
endmodule
