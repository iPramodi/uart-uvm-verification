// apb_if.sv - APB3 signals and protocol assertions. Driver changes signals on the
// falling edge; DUT and monitor sample on the rising edge. irq is here because the
// CPU side watches it.
`include "uvm_macros.svh"

interface apb_if (input logic pclk);
  import uvm_pkg::*;

  logic        presetn;
  logic        psel;
  logic        penable;
  logic        pwrite;
  logic [7:0]  paddr;
  logic [31:0] pwdata;
  logic [31:0] prdata;
  logic        pready;
  logic        pslverr;
  logic        irq;

  task automatic wait_reset_done();
    wait (presetn === 1'b0);
    wait (presetn === 1'b1);
  endtask

  // APB3 protocol rules (AMBA APB spec, operating states)
  // SETUP is always followed by ACCESS.
  a_setup_then_access: assert property (@(posedge pclk) disable iff (!presetn)
                                        (psel && !penable) |=> (psel && penable))
    else `uvm_error("APB_IF", "SETUP cycle not followed by ACCESS cycle")

  // Address, direction and write data are stable from SETUP through ACCESS.
  a_stable_in_access: assert property (@(posedge pclk) disable iff (!presetn)
                                       (psel && penable) |-> ($stable(paddr) && $stable(pwrite) &&
                                                              (!pwrite || $stable(pwdata))))
    else `uvm_error("APB_IF", "paddr/pwrite/pwdata changed during the ACCESS cycle")

  a_enable_needs_sel: assert property (@(posedge pclk) disable iff (!presetn) penable |-> psel)
    else `uvm_error("APB_IF", "penable high while psel low")

  // PENABLE drops after a completed transfer.
  a_enable_drops: assert property (@(posedge pclk) disable iff (!presetn)
                                   (psel && penable && pready) |=> !penable)
    else `uvm_error("APB_IF", "penable stayed high after the transfer completed")

  // PSLVERR only in the ACCESS cycle.
  a_slverr_in_access: assert property (@(posedge pclk) disable iff (!presetn)
                                       pslverr |-> (psel && penable))
    else `uvm_error("APB_IF", "pslverr outside of an ACCESS cycle")

  // No X on control signals out of reset.
  a_no_x_ctrl: assert property (@(posedge pclk) disable iff (!presetn)
                                !$isunknown({psel, penable}) && (!psel || !$isunknown({pwrite, paddr})))
    else `uvm_error("APB_IF", "X/Z on APB control signals")

endinterface
