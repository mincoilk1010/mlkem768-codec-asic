`timescale 1ns/1ps

module top (
    input clk,
    input arstn,
    input i_d_sel
);

mlkem_compress_enc compress_enc (
    clk(clk),
    arstn(arstn),
    i_coef_valid,
    o_coef_ready,
    i_coef_data,
    i_coef_last, 
    i_d_sel(i_d_sel), 
    o_word_valid,
    i_word_ready,
    o_word_data,
    o_word_last,
    o_err_range,
    o_err_proto
);

ciphertext_decoder ciphertext_dec (
    clk(clk),
    rst(arstn),
    word_valid,
    coeff_ready,
    data_in,
    last_in,
    d_sel(i_d_sel),
    coeff_valid,
    word_ready,
    data_out,
    last_out,
    err_proto
);


endmodule