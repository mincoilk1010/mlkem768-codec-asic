`timescale 1ns/1ps

module top (
    input  wire         clk,
    input  wire         rst_n,  
 
    // ---------- Compress path: 12 bit -> 32 bit ----------
    input  wire         enc_s_coef_valid,
    output logic        enc_s_coef_ready,
    input  wire  [11:0] enc_s_coef_data,
    input  wire         enc_s_coef_last,
    input  wire  [1:0]  enc_s_d_sel,
 
    output logic        enc_m_word_valid,
    input  wire         enc_m_word_ready,
    output logic [31:0] enc_m_word_data,
    output logic        enc_m_word_last,
 
    output logic        enc_err_range,
    output logic        enc_err_proto,
 
    // ---------- Decompress path: 32 bit -> 12 bit ----------
    input  wire         dec_s_word_valid,
    output logic        dec_s_word_ready,
    input  wire  [31:0] dec_s_word_data,
    input  wire         dec_s_word_last,
    input  wire  [1:0]  dec_s_d_sel,
 
    output logic        dec_m_coef_valid,
    input  wire         dec_m_coef_ready,
    output logic [11:0] dec_m_coef_data,
    output logic        dec_m_coef_last,
 
    output logic        dec_err_proto
);

mlkem_compress_enc compress_enc (
    .clk(clk),
    .rstn(rst_n),
    .i_coef_valid(enc_s_coef_valid),
    .o_coef_ready(enc_s_coef_ready),
    .i_coef_data(enc_s_coef_data),
    .i_coef_last(enc_s_coef_last),
    .i_d_sel(enc_s_d_sel),
 
    .o_word_valid(enc_m_word_valid),
    .i_word_ready(enc_m_word_ready),
    .o_word_data(enc_m_word_data),
    .o_word_last(enc_m_word_last),
 
    .o_err_range(enc_err_range),
    .o_err_proto(enc_err_proto)
);

ciphertext_decoder ciphertext_dec (
    .clk(clk),
    .rst(rst_n),  
 
    .word_valid(dec_s_word_valid),
    .word_ready(dec_s_word_ready),
    .data_in(dec_s_word_data),
    .last_in(dec_s_word_last),
    .d_sel(dec_s_d_sel),
 
    .coeff_valid(dec_m_coef_valid),
    .coeff_ready(dec_m_coef_ready),
    .data_out(dec_m_coef_data),
    .last_out(dec_m_coef_last),
 
    .err_proto(dec_err_proto)
);


endmodule