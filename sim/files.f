// Compile order: DUT, interfaces, package, top.  Paths are relative to sim/.
// The top module is picked on the verilator command line (tb_top or tb_top_apb).
+incdir+../tb
../rtl/uart_tx.sv
../rtl/uart_rx.sv
../rtl/uart_top.sv
../rtl/uart_apb_regs.sv
../rtl/uart_apb_top.sv
../tb/uart_if.sv
../tb/apb/apb_if.sv
../tb/uart_pkg.sv
../tb/tb_top.sv
../tb/tb_top_apb.sv
