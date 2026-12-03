`timescale 1ns / 1ps

// Q24 requantization with the same rounding and overflow contract as P7-B.
// Stages: bias, multiply, round, residual add, and output clamp/range check.
module requant_branch_p8b (
    input logic clk,rst_n,in_valid,
    input logic signed [31:0] in_acc,in_bias,in_multiplier,in_skip,
    input logic in_residual_en,in_relu_en,
    output logic out_valid,out_overflow,
    output logic signed [31:0] out_data
);
    logic [3:0] valid_pipe;
    logic signed [32:0] biased_q;
    logic signed [31:0] multiplier_q;
    logic signed [64:0] product_q;
    logic signed [41:0] rounded_q, combined_q;
    logic signed [31:0] bias_skip_q, product_skip_q, rounded_skip_q;
    logic bias_relu_q, product_relu_q, rounded_relu_q, combined_relu_q;
    logic round_up;

    // The high bits are floor(product / 2**24). Add one above half,
    // and at exactly half only for a nonnegative product.
    assign round_up=product_q[23] && (!product_q[64] || (|product_q[22:0]));

    // Pipeline data may be stale while invalid. Only the control and visible
    // outputs need reset, so the arithmetic registers can be inferred freely.
    always_ff @(posedge clk) begin
        if (in_valid) begin
            biased_q<=$signed({in_acc[31],in_acc})+$signed({in_bias[31],in_bias});
            multiplier_q<=in_multiplier;
            bias_skip_q<=in_residual_en ? in_skip : 32'sd0;
            bias_relu_q<=in_relu_en;
        end
        if (valid_pipe[0]) begin
            product_q<=biased_q*multiplier_q;
            product_skip_q<=bias_skip_q;
            product_relu_q<=bias_relu_q;
        end
        if (valid_pipe[1]) begin
            rounded_q<=$signed({product_q[64],product_q[64:24]})+$signed({41'd0,round_up});
            rounded_skip_q<=product_skip_q;
            rounded_relu_q<=product_relu_q;
        end
        if (valid_pipe[2]) begin
            combined_q<=rounded_q+$signed({{10{rounded_skip_q[31]}},rounded_skip_q});
            combined_relu_q<=rounded_relu_q;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_pipe<='0;
            out_valid<=1'b0;
            out_overflow<=1'b0;
            out_data<='0;
        end else begin
            valid_pipe<={valid_pipe[2:0],in_valid};
            out_valid<=valid_pipe[3];
            out_overflow<=1'b0;
            if (valid_pipe[3]) begin
                if (combined_relu_q) begin
                    if (combined_q[41]) out_data<=32'sd0;
                    else if (|combined_q[40:7]) out_data<=32'sd127;
                    else out_data<={25'd0,combined_q[6:0]};
                end else begin
                    out_data<=combined_q[31:0];
                    out_overflow<=combined_q[41:31]!={11{combined_q[31]}};
                end
            end
        end
    end

    // synthesis translate_off
    always @(posedge clk) if (rst_n && in_valid)
        if ($isunknown({in_multiplier,in_residual_en,in_relu_en}) || in_multiplier<0)
            $fatal(1,"P8-B: unknown control or negative multiplier");
    // synthesis translate_on
endmodule
