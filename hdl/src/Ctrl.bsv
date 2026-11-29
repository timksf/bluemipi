package Ctrl;

import Connectable :: *;
import BlueCSRCore :: *;

/*
 * Control plane of a component, beside its data path (copy of bluerf hdl/src/common/Ctrl.bsv, 3d83a6c).
 * settings: the current configuration, driven continuously by the owner of the settings (e.g. a register map).
 *           The component samples it at frame start; there is no handshake and nothing is consumed.
 * events:   single cycle strobes (e.g. clipped sample, dropped packet). The component keeps no
 *           software visible state, counters and status live in the register map.
 */
interface Ctrl_ifc#(type s_t, type e_t);
    (* always_ready *)
    method Action settings(s_t s);
    (* always_ready *)
    method e_t events;
endinterface

//the register map side of a Ctrl_ifc
interface CtrlRegs_ifc#(type s_t, type e_t);
    method s_t settings;
    method Action events(e_t e);
endinterface

typedef Bit#(0) NoSettings_t;
typedef Bit#(0) NoEvents_t;

//control plane of a disabled component: settings are ignored and the events stay at e
function Ctrl_ifc#(s_t, e_t) idle_ctrl(e_t e);
    return interface Ctrl_ifc;
        method Action settings(s_t s) = noAction;
        method events = e;
    endinterface;
endfunction

//register map side of a component without a map: constant settings, events are dropped
function CtrlRegs_ifc#(s_t, e_t) idle_regs(s_t s);
    return interface CtrlRegs_ifc;
        method settings = s;
        method Action events(e_t e) = noAction;
    endinterface;
endfunction

//csr_block for an optional component: the map exists only when present, otherwise absent takes its place and no address space is used
module [BlueCSRCtx_t#(aw, dw)] csr_block_opt#(Integer base, Integer size, String prefix, BlueCSRCtx_t#(aw, dw, i) child, Bool present, i absent)(i);
    i r = absent;
    if(present) r <- csr_block(base, size, prefix, child);
    return r;
endmodule

//settings and events are separate rules: settings are read by the component's rules, events written by them
//an empty settings or events type (NoSettings_t, NoEvents_t) needs no rule
instance Connectable#(CtrlRegs_ifc#(s_t, e_t), Ctrl_ifc#(s_t, e_t)) provisos(Bits#(s_t, s_w), Bits#(e_t, e_w));
    module mkConnection#(CtrlRegs_ifc#(s_t, e_t) regs, Ctrl_ifc#(s_t, e_t) ctrl)(Empty);
        if(valueOf(s_w) > 0) begin
            (* fire_when_enabled, no_implicit_conditions *)
            rule r_settings;
                ctrl.settings(regs.settings);
            endrule
        end

        if(valueOf(e_w) > 0) begin
            (* fire_when_enabled, no_implicit_conditions *)
            rule r_events;
                regs.events(ctrl.events);
            endrule
        end
    endmodule
endinstance

endpackage
