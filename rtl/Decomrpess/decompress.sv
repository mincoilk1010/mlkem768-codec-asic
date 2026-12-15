`timescale 1ns / 1ps

module decompress(
  input logic [9:0] data_in,
  input logic [3:0] d,
  
  output logic [11:0] data_out
);
  
  logic [21:0] tmp;
  
  always_comb begin
    case(d)
      1: begin
        tmp = data_in * 22'd3329 + 22'd1;
        data_out = tmp[12:1]; 
      end
      4: begin
        tmp = data_in * 22'd3329 + 22'd8;
        data_out = tmp[15:4]; 
      end 
      10: begin
        tmp = data_in * 22'd3329 + 22'd512;
        data_out = tmp[21:10]; 
      end 
      default: begin
        tmp = 22'd0;
        data_out = 12'd0;
      end
    endcase
  end
  
endmodule
