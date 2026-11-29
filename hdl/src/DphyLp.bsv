package DphyLp;

import Vector :: *;

/*
 * D-PHY low-power state tracking for n data lanes and the clock lane, in a free-running control clock
 * (the HS clock may stop). Each LP pair {n, p} passes a two-flop synchronizer and a glitch filter that
 * takes a level only after it was stable for filter + 1 cycles. A data lane leaves its stop state (LP-11)
 * on an HS request (LP-01) or, when the shunt-loaded LP-01 was too weak to see, directly on LP-00. It is
 * armed once LP-00 has lasted the settle time (T_HS-SETTLE, so the HS receivers' output during the
 * LP-01/LP-00 bridge is ignored) and until it returns to LP-11; LP-10 from stop is an escape entry and does
 * not arm. The clock lane is in HS unless it rests in LP-11, so a continuous clock reads as HS.
 */
typedef enum {
    LP_WAIT_STOP,       //after reset until the first LP-11
    LP_STOP,
    LP_HS_REQUEST,      //LP-01 seen
    LP_HS,              //LP-00 or HS
    LP_ESCAPE           //LP-10 from stop, until LP-11
} DphyLaneState_t deriving(Bits, Eq, FShow);

(* always_ready *)
interface DphyLp_ifc#(numeric type n);
    (* always_enabled *)
    method Action lp(Bit#(2) clk, Vector#(n, Bit#(2)) data);    //asynchronous pins, {n, p} per lane
    (* always_enabled *)
    method Action settle(UInt#(8) cycles);                      //LP-00 time before a lane is armed
    method Vector#(n, Bool)            armed;                   //HS burst in progress, after the settle time
    method Vector#(n, DphyLaneState_t) state;
    method Bool                        clk_hs;
    method Vector#(n, Bool)            sot;                     //pulse: a lane leaves stop towards HS
    method Vector#(n, Bool)            eot;                     //pulse: a lane returns from an HS burst
    method Vector#(n, Bool)            esc;                     //pulse: escape entry
    method Bit#(2)                     clk_levels;              //filtered levels, {n, p}
    method Vector#(n, Bit#(2))         data_levels;
endinterface

interface LpFilter_ifc;
    method Action  sample(Bit#(2) v);
    method Bit#(2) levels;
endinterface

//two flops, then a level is taken once it was stable for filter + 1 cycles
module mkLpFilter#(Integer filter)(LpFilter_ifc);
    Reg#(Bit#(2))  rg_meta  <- mkReg('b11);
    Reg#(Bit#(2))  rg_sync  <- mkReg('b11);
    Reg#(Bit#(2))  rg_cand  <- mkReg('b11);
    Reg#(UInt#(4)) rg_count <- mkReg(0);
    Reg#(Bit#(2))  rg_out   <- mkReg('b11);
    Wire#(Bit#(2)) w_in     <- mkBypassWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_filter;
        rg_meta <= w_in;
        rg_sync <= rg_meta;
        if(rg_sync != rg_cand) begin
            rg_cand  <= rg_sync;
            rg_count <= 0;
        end else if(rg_count == fromInteger(filter)) begin
            rg_out <= rg_cand;
        end else begin
            rg_count <= rg_count + 1;
        end
    endrule

    method Action sample(v);
        w_in <= v;
    endmethod

    method levels = rg_out;
endmodule

module mkDphyLp#(Integer filter)(DphyLp_ifc#(n));
    LpFilter_ifc                         i_clk    <- mkLpFilter(filter);
    Vector#(n, LpFilter_ifc)             i_data   <- replicateM(mkLpFilter(filter));
    Reg#(Vector#(n, DphyLaneState_t))    rg_state <- mkReg(replicate(LP_WAIT_STOP));
    Reg#(Vector#(n, Bool))               rg_sot   <- mkReg(replicate(False));
    Reg#(Vector#(n, Bool))               rg_eot   <- mkReg(replicate(False));
    Reg#(Vector#(n, Bool))               rg_esc   <- mkReg(replicate(False));
    Reg#(Vector#(n, UInt#(8)))           rg_hs    <- mkReg(replicate(0));      //cycles in LP_HS, saturating
    Reg#(Vector#(n, Bool))               rg_armed <- mkReg(replicate(False));
    Wire#(UInt#(8))                      w_settle <- mkBypassWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lanes;
        Vector#(n, DphyLaneState_t) st  = rg_state;
        Vector#(n, Bool)            sot = replicate(False);
        Vector#(n, Bool)            eot = replicate(False);
        Vector#(n, Bool)            esc = replicate(False);
        for(Integer l = 0; l < valueOf(n); l = l + 1) begin
            Bit#(2) v = i_data[l].levels;       //{n, p}: 'b11 LP-11, 'b10 LP-01, 'b01 LP-10, 'b00 LP-00
            case(st[l])
                LP_WAIT_STOP: if(v == 'b11) st[l] = LP_STOP;
                LP_STOP: begin
                    if(v == 'b10) begin
                        st[l]  = LP_HS_REQUEST;
                        sot[l] = True;
                    end else if(v == 'b00) begin
                        st[l]  = LP_HS;
                        sot[l] = True;
                    end else if(v == 'b01) begin
                        st[l]  = LP_ESCAPE;
                        esc[l] = True;
                    end
                end
                LP_HS_REQUEST: begin
                    if(v == 'b00)      st[l] = LP_HS;
                    else if(v == 'b11) st[l] = LP_STOP;
                end
                LP_HS: begin
                    if(v == 'b11) begin
                        st[l]  = LP_STOP;
                        eot[l] = True;
                    end
                end
                LP_ESCAPE: if(v == 'b11) st[l] = LP_STOP;
            endcase
        end
        //settle: count the cycles a lane spends in LP_HS, armed once they reach the settle time
        Vector#(n, UInt#(8)) hs    = rg_hs;
        Vector#(n, Bool)     armed = newVector;
        for(Integer l = 0; l < valueOf(n); l = l + 1) begin
            if(st[l] != LP_HS)      hs[l] = 0;
            else if(hs[l] != 255)   hs[l] = hs[l] + 1;
            armed[l] = st[l] == LP_HS && hs[l] > w_settle;
        end
        rg_hs    <= hs;
        rg_armed <= armed;
        rg_state <= st;
        rg_sot   <= sot;
        rg_eot   <= eot;
        rg_esc   <= esc;
    endrule

    function Bit#(2) get_levels(LpFilter_ifc f) = f.levels;

    method Action lp(clk, data);
        i_clk.sample(clk);
        for(Integer l = 0; l < valueOf(n); l = l + 1)
            i_data[l].sample(data[l]);
    endmethod

    method Action settle(cycles);
        w_settle <= cycles;
    endmethod

    method armed       = rg_armed;
    method state       = rg_state;
    method clk_hs      = i_clk.levels != 'b11;
    method sot         = rg_sot;
    method eot         = rg_eot;
    method esc         = rg_esc;
    method clk_levels  = i_clk.levels;
    method data_levels = map(get_levels, i_data);
endmodule

endpackage
