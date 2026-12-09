module simf_alu
  (
   alu_source1_data,
   alu_source2_data,
   alu_source3_data, //TODO
   alu_source_vcc_value,
   alu_source_exec_value,
   alu_control,
   alu_start,
   alu_vgpr_dest_data,
   alu_sgpr_dest_data,
   alu_dest_vcc_value,
   alu_done,
   clk,
   rst
   );

   //TODO check overflow for signed and unsigned

   input clk;
   input rst;

   input [31:0]  alu_source1_data;
   input [31:0]  alu_source2_data;
   input [31:0]  alu_source3_data;
   input         alu_source_vcc_value;
   input         alu_source_exec_value;

   input [31:0]  alu_control;
   input         alu_start;

   output [31:0] alu_vgpr_dest_data;
   output        alu_sgpr_dest_data;
   output        alu_dest_vcc_value;
   output        alu_done;

   reg [31:0]    alu_vgpr_dest_data;
   reg           alu_done;
   reg           alu_dest_vcc_value;

   reg [31:0] final_source1_data;
   reg [31:0] final_source2_data;
	 reg [31:0] final_source3_data; // VIN
	 reg [31:0] temp_dest_data; 		//VIN


	 //Signals used by the fpu
   reg [31:0] fpu_opa_i;
   reg [31:0] fpu_opb_i;
   reg [2:0] fpu_op_i;
   wire [1:0] fpu_rmode_i;
   wire [31:0] fpu_output_o;
   reg fpu_start_i;
   wire fpu_ready_o;

   assign fpu_rmode_i = 2'b00;

   fpu_arith fpu(
               .clk(clk),
               .rst(rst),
               .opa_i(fpu_opa_i),
               .opb_i(fpu_opb_i),
               .fpu_op_i(fpu_op_i),
               .rmode_i(fpu_rmode_i),
               .output_o(fpu_output_o),
               .start_i(fpu_start_i),
               .ready_o(fpu_ready_o),
               .ine_o(),
               .overflow_o(),
               .underflow_o(),
               .div_zero_o(),
               .inf_o(),
               .zero_o(),
               .qnan_o(),
               .snan_o()
               );

   function [31:0] f32_sqrt;
      input [31:0] x;
      reg        sign;
      reg [7:0]  exp;
      reg [22:0] frac;
      reg [23:0] norm_mant;
      integer    eff_exp;
      reg [49:0] rad;
      reg [51:0] rem;
      reg [24:0] q;
      reg [51:0] trial;
      reg [7:0]  res_exp;
      reg [23:0] mant_round;
      reg        round_up;
      integer    i;
      begin
         sign = x[31];
         exp  = x[30:23];
         frac = x[22:0];
         if (exp == 8'hFF && frac != 23'd0) begin
            f32_sqrt = 32'h7FC0_0000;
         end else if (exp == 8'h00 && frac == 23'd0) begin
            f32_sqrt = {sign, 31'd0};
         end else if (sign) begin
            f32_sqrt = 32'h7FC0_0000;
         end else if (exp == 8'hFF) begin
            f32_sqrt = 32'h7F80_0000;
         end else begin
            if (exp == 8'h00) begin
               norm_mant = {1'b0, frac};
               eff_exp   = -126;
               for (i = 0; i < 23; i = i + 1) begin
                  if (!norm_mant[23]) begin
                     norm_mant = {norm_mant[22:0], 1'b0};
                     eff_exp   = eff_exp - 1;
                  end
               end
            end else begin
               norm_mant = {1'b1, frac};
               eff_exp   = {24'd0, exp} - 127;
            end
            if (eff_exp[0] == 1'b0) begin
               rad = {1'b0, norm_mant, 25'd0};
            end else begin
               rad = {norm_mant, 26'd0};
            end
            res_exp = eff_exp[8:1] + 8'd127;
            rem = 52'd0;
            q   = 25'd0;
            for (i = 0; i < 25; i = i + 1) begin
               rem   = {rem[49:0], rad[49:48]};
               rad   = {rad[47:0], 2'b00};
               trial = {25'd0, q, 2'b01};
               if (rem >= trial) begin
                  rem = rem - trial;
                  q   = {q[23:0], 1'b1};
               end else begin
                  q   = {q[23:0], 1'b0};
               end
            end
            round_up   = q[0] & ((|rem) | q[1]);
            mant_round = {1'b0, q[23:1]} + {23'd0, round_up};
            if (mant_round[23])
               f32_sqrt = {1'b0, res_exp + 8'd1, 23'd0};
            else
               f32_sqrt = {1'b0, res_exp, mant_round[22:0]};
         end
      end
   endfunction

   assign alu_sgpr_dest_data = alu_dest_vcc_value;

   // Two-phase multiply-then-add sequencing for V_MAC_F32, V_MADMK_F32, V_MAD_F32
   wire is_mad_op = alu_source_exec_value &&
                    ((alu_control[31:24] == `ALU_VOP2_FORMAT &&
                      (alu_control[11:0] == 12'h01F || alu_control[11:0] == 12'h020)) ||
                     (alu_control[31:24] == `ALU_VOP3A_FORMAT && alu_control[11:0] == 12'h141));
   reg        mad_add_phase;
   reg        mad_done_reg;
   reg [31:0] mad_prod_reg;
   reg [31:0] mad_result_reg;

   always @(posedge clk or posedge rst) begin
      if (rst) begin
         mad_add_phase  <= 1'b0;
         mad_done_reg   <= 1'b0;
         mad_prod_reg   <= 32'b0;
         mad_result_reg <= 32'b0;
      end else if (alu_start || !is_mad_op) begin
         mad_add_phase  <= 1'b0;
         mad_done_reg   <= 1'b0;
      end else if (!mad_add_phase && !mad_done_reg && fpu_ready_o) begin
         mad_add_phase  <= 1'b1;
         mad_prod_reg   <= fpu_output_o;
      end else if (mad_add_phase && fpu_ready_o) begin
         mad_add_phase  <= 1'b0;
         mad_done_reg   <= 1'b1;
         mad_result_reg <= fpu_output_o;
      end
   end
   
   
   always @* begin
      casex(alu_control[31:24])
         {`ALU_VOP3A_FORMAT} :
            begin
               final_source1_data <= {(alu_control[`ALU_VOP3A_ABS1_POS] ? 1'b0 : alu_source1_data[31]) ^ alu_control[`ALU_VOP3A_NEG1_POS], alu_source1_data[30:0]};
               final_source2_data <= {(alu_control[`ALU_VOP3A_ABS2_POS] ? 1'b0 : alu_source2_data[31]) ^ alu_control[`ALU_VOP3A_NEG2_POS], alu_source2_data[30:0]};
               final_source3_data <= {(alu_control[`ALU_VOP3A_ABS3_POS] ? 1'b0 : alu_source3_data[31]) ^ alu_control[`ALU_VOP3A_NEG3_POS], alu_source3_data[30:0]};
            end
         {`ALU_VOP3B_FORMAT} :
            begin
               final_source1_data <= {alu_source1_data[31] ^ alu_control[`ALU_VOP3B_NEG1_POS], alu_source1_data[30:0]};
               final_source2_data <= {alu_source2_data[31] ^ alu_control[`ALU_VOP3B_NEG2_POS], alu_source2_data[30:0]};
               final_source3_data <= {alu_source3_data[31] ^ alu_control[`ALU_VOP3B_NEG3_POS], alu_source3_data[30:0]};
            end
         default : //VOP1, VOP2 and VOPC
            begin
               final_source1_data <= alu_source1_data;
               final_source2_data <= alu_source2_data;
							 final_source3_data <= alu_source3_data; //VIN
            end
      endcase
   end // always @ (...

   wire f32_a_nan = (final_source1_data[30:23] == 8'hFF) && (final_source1_data[22:0] != 23'd0);
   wire f32_b_nan = (final_source2_data[30:23] == 8'hFF) && (final_source2_data[22:0] != 23'd0);
   wire f32_any_nan = f32_a_nan || f32_b_nan;
   wire f32_both_zero = (final_source1_data[30:0] == 31'd0) && (final_source2_data[30:0] == 31'd0);
   wire f32_eq = !f32_any_nan && (f32_both_zero || (final_source1_data == final_source2_data));
   wire f32_lt = !f32_any_nan && !f32_both_zero && (
                    (final_source1_data[31] && !final_source2_data[31]) ||
                    (!final_source1_data[31] && !final_source2_data[31] && (final_source1_data[30:0] < final_source2_data[30:0])) ||
                    (final_source1_data[31] && final_source2_data[31] && (final_source1_data[30:0] > final_source2_data[30:0]))
                 );
   wire f32_gt = !f32_any_nan && !f32_both_zero && (
                    (!final_source1_data[31] && final_source2_data[31]) ||
                    (!final_source1_data[31] && !final_source2_data[31] && (final_source1_data[30:0] > final_source2_data[30:0])) ||
                    (final_source1_data[31] && final_source2_data[31] && (final_source1_data[30:0] < final_source2_data[30:0]))
                 );
   wire f32_le = f32_lt || f32_eq;
   wire f32_ge = f32_gt || f32_eq;
   wire f32_lg = f32_lt || f32_gt;

   always @* begin
      casex({alu_source_exec_value, alu_control[31:24], alu_control[11:0]})
         {1'b0, 8'h??, 12'h???} : //EXEC disabled
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'b000;
               fpu_opa_i <= final_source1_data;
               fpu_opb_i <= final_source2_data;
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= (alu_control[31:24] == `ALU_VOPC_FORMAT || (alu_control[31:24] == `ALU_VOP3A_FORMAT && alu_control[11:8] == 4'h0)) ? 1'b0 : alu_source_vcc_value;
           end
         {1'b1, `ALU_VOP2_FORMAT, 12'h003} : //V_ADD_F32
            begin
               alu_done <= fpu_ready_o;
               fpu_start_i <= alu_start;
               fpu_op_i <= 3'b000;
               fpu_opa_i <= final_source1_data;
               fpu_opb_i <= final_source2_data;
               alu_vgpr_dest_data <= fpu_output_o;
               alu_dest_vcc_value <= alu_source_vcc_value;
           end
         {1'b1, `ALU_VOP2_FORMAT, 12'h004} : //V_SUB_F32
            begin
               alu_done <= fpu_ready_o;
               fpu_start_i <= alu_start;
               fpu_op_i <= 3'b001;
               fpu_opa_i <= final_source1_data;
               fpu_opb_i <= final_source2_data;
               alu_vgpr_dest_data <= fpu_output_o;
               alu_dest_vcc_value <= alu_source_vcc_value;
           end
         {1'b1, `ALU_VOP2_FORMAT, 12'h005} : //V_SUBREV_F32
            begin
               alu_done <= fpu_ready_o;
               fpu_start_i <= alu_start;
               fpu_op_i <= 3'b001;
               fpu_opa_i <= final_source2_data;
               fpu_opb_i <= final_source1_data;
               alu_vgpr_dest_data <= fpu_output_o;
               alu_dest_vcc_value <= alu_source_vcc_value;
           end
         {1'b1, `ALU_VOP2_FORMAT, 12'h010} : //V_MAX_F32  - VIN
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= f32_a_nan ? final_source2_data : (f32_b_nan ? final_source1_data : (f32_both_zero ? ((final_source1_data[31] && final_source2_data[31]) ? 32'h8000_0000 : 32'h0000_0000) : (f32_ge ? final_source1_data : final_source2_data)));
               alu_dest_vcc_value <= alu_source_vcc_value;
						end
         {1'b1, `ALU_VOP1_FORMAT, 12'h02A} : //V_RCP_F32  - VIN
            begin
               alu_done <= fpu_ready_o;
               fpu_start_i <= alu_start;
               fpu_op_i <= 3'b011;
               fpu_opa_i <= 32'h3f80_0000;
               fpu_opb_i <= final_source1_data;
               alu_vgpr_dest_data <= fpu_output_o;
               alu_dest_vcc_value <= alu_source_vcc_value;
						end
         {1'b1, `ALU_VOP2_FORMAT, 12'h008} : //V_MUL_F32
            begin
               alu_done <= fpu_ready_o;
               fpu_start_i <= alu_start;
               fpu_op_i <= 3'b010;
               fpu_opa_i <= final_source1_data;
               fpu_opb_i <= final_source2_data;
               alu_vgpr_dest_data <= fpu_output_o;
               alu_dest_vcc_value <= alu_source_vcc_value;
           end
         {1'b1, `ALU_VOP2_FORMAT, 12'h01F} : //V_MAC_F32
            begin
               alu_dest_vcc_value <= alu_source_vcc_value;
               alu_vgpr_dest_data <= mad_done_reg ? mad_result_reg : fpu_output_o;
               if (alu_start) begin
                  fpu_start_i <= 1'b1;
                  fpu_op_i    <= 3'b010;
                  fpu_opa_i   <= final_source1_data;
                  fpu_opb_i   <= final_source2_data;
                  alu_done    <= 1'b0;
               end else if (mad_done_reg) begin
                  fpu_start_i <= 1'b0;
                  fpu_op_i    <= 3'b000;
                  fpu_opa_i   <= mad_prod_reg;
                  fpu_opb_i   <= final_source3_data;
                  alu_done    <= 1'b1;
               end else if (!mad_add_phase) begin
                  if (fpu_ready_o) begin
                     fpu_start_i <= 1'b1;
                     fpu_op_i    <= 3'b000;
                     fpu_opa_i   <= fpu_output_o;
                     fpu_opb_i   <= final_source3_data;
                  end else begin
                     fpu_start_i <= 1'b0;
                     fpu_op_i    <= 3'b010;
                     fpu_opa_i   <= final_source1_data;
                     fpu_opb_i   <= final_source2_data;
                  end
                  alu_done <= 1'b0;
               end else begin
                  fpu_start_i <= 1'b0;
                  fpu_op_i    <= 3'b000;
                  fpu_opa_i   <= mad_prod_reg;
                  fpu_opb_i   <= final_source3_data;
                  alu_done    <= fpu_ready_o;
               end
            end
         {1'b1, `ALU_VOP2_FORMAT, 12'h020} : //V_MADMK_F32
            begin
               alu_dest_vcc_value <= alu_source_vcc_value;
               alu_vgpr_dest_data <= mad_done_reg ? mad_result_reg : fpu_output_o;
               if (alu_start) begin
                  fpu_start_i <= 1'b1;
                  fpu_op_i    <= 3'b010;
                  fpu_opa_i   <= final_source1_data;
                  fpu_opb_i   <= final_source3_data;
                  alu_done    <= 1'b0;
               end else if (mad_done_reg) begin
                  fpu_start_i <= 1'b0;
                  fpu_op_i    <= 3'b000;
                  fpu_opa_i   <= mad_prod_reg;
                  fpu_opb_i   <= final_source2_data;
                  alu_done    <= 1'b1;
               end else if (!mad_add_phase) begin
                  if (fpu_ready_o) begin
                     fpu_start_i <= 1'b1;
                     fpu_op_i    <= 3'b000;
                     fpu_opa_i   <= fpu_output_o;
                     fpu_opb_i   <= final_source2_data;
                  end else begin
                     fpu_start_i <= 1'b0;
                     fpu_op_i    <= 3'b010;
                     fpu_opa_i   <= final_source1_data;
                     fpu_opb_i   <= final_source3_data;
                  end
                  alu_done <= 1'b0;
               end else begin
                  fpu_start_i <= 1'b0;
                  fpu_op_i    <= 3'b000;
                  fpu_opa_i   <= mad_prod_reg;
                  fpu_opb_i   <= final_source2_data;
                  alu_done    <= fpu_ready_o;
               end
            end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h141} : //V_MAD_F32
            begin
               alu_dest_vcc_value <= alu_source_vcc_value;
               alu_vgpr_dest_data <= mad_done_reg ? mad_result_reg : fpu_output_o;
               if (alu_start) begin
                  fpu_start_i <= 1'b1;
                  fpu_op_i    <= 3'b010;
                  fpu_opa_i   <= final_source1_data;
                  fpu_opb_i   <= final_source2_data;
                  alu_done    <= 1'b0;
               end else if (mad_done_reg) begin
                  fpu_start_i <= 1'b0;
                  fpu_op_i    <= 3'b000;
                  fpu_opa_i   <= mad_prod_reg;
                  fpu_opb_i   <= final_source3_data;
                  alu_done    <= 1'b1;
               end else if (!mad_add_phase) begin
                  if (fpu_ready_o) begin
                     fpu_start_i <= 1'b1;
                     fpu_op_i    <= 3'b000;
                     fpu_opa_i   <= fpu_output_o;
                     fpu_opb_i   <= final_source3_data;
                  end else begin
                     fpu_start_i <= 1'b0;
                     fpu_op_i    <= 3'b010;
                     fpu_opa_i   <= final_source1_data;
                     fpu_opb_i   <= final_source2_data;
                  end
                  alu_done <= 1'b0;
               end else begin
                  fpu_start_i <= 1'b0;
                  fpu_op_i    <= 3'b000;
                  fpu_opa_i   <= mad_prod_reg;
                  fpu_opb_i   <= final_source3_data;
                  alu_done    <= fpu_ready_o;
               end
            end
         {1'b1, `ALU_VOPC_FORMAT, 12'h000} : //V_CMP_F_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= 1'b0;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h001} : //V_CMP_LT_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_lt;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h002} : //V_CMP_EQ_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_eq;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h003} : //V_CMP_LE_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_le;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h004} : //V_CMP_GT_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_gt;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h005} : //V_CMP_LG_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_lg;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h006} : //V_CMP_GE_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_ge;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h009} : //V_CMP_NGE_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_ge;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h00A} : //V_CMP_NLG_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_lg;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h00B} : //V_CMP_NGT_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_gt;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h00C} : //V_CMP_NLE_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_le;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h00D} : //V_CMP_NEQ_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_eq;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h00E} : //V_CMP_NLT_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_lt;
           end
         {1'b1, `ALU_VOPC_FORMAT, 12'h00F} : //V_CMP_TRU_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= 1'b1;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h000} : //V_CMP_F_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= 1'b0;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h001} : //V_CMP_LT_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_lt;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h002} : //V_CMP_EQ_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_eq;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h003} : //V_CMP_LE_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_le;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h004} : //V_CMP_GT_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_gt;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h005} : //V_CMP_LG_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_lg;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h006} : //V_CMP_GE_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= f32_ge;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h009} : //V_CMP_NGE_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_ge;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h00A} : //V_CMP_NLG_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_lg;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h00B} : //V_CMP_NGT_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_gt;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h00C} : //V_CMP_NLE_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_le;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h00D} : //V_CMP_NEQ_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_eq;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h00E} : //V_CMP_NLT_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= !f32_lt;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h00F} : //V_CMP_TRU_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'bxxx;
               fpu_opa_i <= {32{1'bx}};
               fpu_opb_i <= {32{1'bx}};
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= 1'b1;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h103} : //V_ADD_F32
            begin
               alu_done <= fpu_ready_o;
               fpu_start_i <= alu_start;
               fpu_op_i <= 3'b000;
               fpu_opa_i <= final_source1_data;
               fpu_opb_i <= final_source2_data;
               alu_vgpr_dest_data <= fpu_output_o;
               alu_dest_vcc_value <= alu_source_vcc_value;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h104} : //V_SUB_F32
            begin
               alu_done <= fpu_ready_o;
               fpu_start_i <= alu_start;
               fpu_op_i <= 3'b001;
               fpu_opa_i <= final_source1_data;
               fpu_opb_i <= final_source2_data;
               alu_vgpr_dest_data <= fpu_output_o;
               alu_dest_vcc_value <= alu_source_vcc_value;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h105} : //V_SUBREV_F32
            begin
               alu_done <= fpu_ready_o;
               fpu_start_i <= alu_start;
               fpu_op_i <= 3'b001;
               fpu_opa_i <= final_source2_data;
               fpu_opb_i <= final_source1_data;
               alu_vgpr_dest_data <= fpu_output_o;
               alu_dest_vcc_value <= alu_source_vcc_value;
           end
         {1'b1, `ALU_VOP3A_FORMAT, 12'h108} : //V_MUL_F32
            begin
               alu_done <= fpu_ready_o;
               fpu_start_i <= alu_start;
               fpu_op_i <= 3'b010;
               fpu_opa_i <= final_source1_data;
               fpu_opb_i <= final_source2_data;
               alu_vgpr_dest_data <= fpu_output_o;
               alu_dest_vcc_value <= alu_source_vcc_value;
           end
         {1'b1, `ALU_VOP1_FORMAT, 12'h033} : //V_SQRT_F32
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'b000;
               fpu_opa_i <= 32'b0;
               fpu_opb_i <= 32'b0;
               alu_vgpr_dest_data <= f32_sqrt(final_source1_data);
               alu_dest_vcc_value <= alu_source_vcc_value;
            end
         default :
            begin
               alu_done <= 1'b1;
               fpu_start_i <= 1'b0;
               fpu_op_i <= 3'b000;
               fpu_opa_i <= 32'b0;
               fpu_opb_i <= 32'b0;
               alu_vgpr_dest_data <= {32{1'bx}};
               alu_dest_vcc_value <= alu_source_vcc_value;
           end
      endcase
   end // always @ (...
endmodule
