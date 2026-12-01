package DphyLp;

import Vector :: *;

typedef enum {
    LP_WAIT_STOP,       //after reset until the first LP-11
    LP_STOP,
    LP_HS_REQUEST,      //LP-01 seen
    LP_HS,              //LP-00 or HS
    LP_ESCAPE           //LP-10 from stop, until LP-11
} DphyLaneState_t deriving(Bits, Eq, FShow);

//LP levels as {n, p}
Bit#(2) lp_00 = 'b00;
Bit#(2) lp_01 = 'b10;
Bit#(2) lp_10 = 'b01;
Bit#(2) lp_11 = 'b11;

(* always_ready *)
interface DphyLp_ifc#(numeric type n);
    (* always_enabled *)
    method Action lp(Bit#(2) clk, Vector#(n, Bit#(2)) data);    //asynchronous pins, {n, p} per lane
    (* always_enabled *)
    method Action settle(UInt#(8) cycles);                      //LP-00 time before a lane is armed
    method Vector#(n, Bool)            armed;                   //HS burst in progress, after the settle time
    method Vector#(n, DphyLaneState_t) state;
    method Bool                        clk_hs;                  //not in LP-11, so a continuous clock reads as HS
    method Vector#(n, Bool)            sot;                     //pulse, a lane leaves stop towards HS
    method Vector#(n, Bool)            eot;                     //pulse, a lane returns from an HS burst
    method Vector#(n, Bool)            esc;                     //pulse, escape entry
    method Bit#(2)                     clk_levels;              //filtered levels, {n, p}
endinterface

interface LpFilter_ifc;
    method Action  sample(Bit#(2) v);
    method Bit#(2) levels;
endinterface

//synchronizer and glitch filter, takes a level that was stable for filter + 1 cycles
module mkLpFilter#(Integer filter, Bit#(2) reset_level)(LpFilter_ifc);
    Reg#(Bit#(2))  rg_meta  <- mkReg(reset_level);
    Reg#(Bit#(2))  rg_sync  <- mkReg(reset_level);
    Reg#(Bit#(2))  rg_cand  <- mkReg(reset_level);
    Reg#(UInt#(4)) rg_count <- mkReg(0);
    Reg#(Bit#(2))  rg_out   <- mkReg(reset_level);
    Wire#(Bit#(2)) w_in     <- mkBypassWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_filter;
        Bool changed = rg_sync != rg_cand;
        Bool stable  = rg_count == fromInteger(filter);
        rg_meta <= w_in;
        rg_sync <= rg_meta;
        if(changed) begin
            rg_cand  <= rg_sync;
            rg_count <= 0;
        end else if(stable) begin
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

interface DphyLane_ifc;
    method Action          sample(Bit#(2) v);
    method Action          settle(UInt#(8) cycles);
    method Bool            armed;
    method DphyLaneState_t state;
    method Bool            sot;
    method Bool            eot;
    method Bool            esc;
endinterface

/*
 * Low-power state of one data lane. It also leaves stop directly on LP-00, because a shunt-loaded LP-01 can be too
 * weak to see. The lane is armed from the end of the settle time (T_HS-SETTLE) until LP-11. The filter resets to
 * LP-00, so only a real LP-11 ends the wait for stop.
 */
module mkDphyLane#(Integer filter)(DphyLane_ifc);
    LpFilter_ifc          i_filter <- mkLpFilter(filter, lp_00);
    Reg#(DphyLaneState_t) rg_state <- mkReg(LP_WAIT_STOP);
    Reg#(UInt#(8))        rg_hs    <- mkReg(0);             //cycles in LP_HS, saturating
    Reg#(Bool)            rg_armed <- mkReg(False);
    Reg#(Bool)            rg_sot   <- mkReg(False);
    Reg#(Bool)            rg_eot   <- mkReg(False);
    Reg#(Bool)            rg_esc   <- mkReg(False);
    Wire#(UInt#(8))       w_settle <- mkBypassWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_state;
        Bit#(2)         v    = i_filter.levels;
        DphyLaneState_t next = rg_state;
        Bool            sot  = False;
        Bool            eot  = False;
        Bool            esc  = False;
        case(rg_state)
            LP_WAIT_STOP: begin
                if(v == lp_11) next = LP_STOP;
            end
            LP_STOP: begin
                if(v == lp_01) begin
                    next = LP_HS_REQUEST;
                    sot  = True;
                end else if(v == lp_00) begin
                    next = LP_HS;
                    sot  = True;
                end else if(v == lp_10) begin
                    next = LP_ESCAPE;
                    esc  = True;
                end
            end
            LP_HS_REQUEST: begin
                if(v == lp_00)      next = LP_HS;
                else if(v == lp_11) next = LP_STOP;
            end
            LP_HS: begin
                if(v == lp_11) begin
                    next = LP_STOP;
                    eot  = True;
                end
            end
            LP_ESCAPE: begin
                if(v == lp_11) next = LP_STOP;
            end
        endcase

        Bool     in_hs = next == LP_HS;
        UInt#(8) hs    = in_hs ? satPlus(Sat_Bound, rg_hs, 1) : 0;
        rg_state <= next;
        rg_hs    <= hs;
        rg_armed <= in_hs && hs > w_settle;
        rg_sot   <= sot;
        rg_eot   <= eot;
        rg_esc   <= esc;
    endrule

    method Action sample(v);
        i_filter.sample(v);
    endmethod

    method Action settle(cycles);
        w_settle <= cycles;
    endmethod

    method armed = rg_armed;
    method state = rg_state;
    method sot   = rg_sot;
    method eot   = rg_eot;
    method esc   = rg_esc;
endmodule

//D-PHY low-power state of n data lanes and the clock lane, in a free-running control clock as the HS clock may stop
module mkDphyLp#(Integer filter)(DphyLp_ifc#(n));
    LpFilter_ifc             i_clk   <- mkLpFilter(filter, lp_11);
    Vector#(n, DphyLane_ifc) i_lanes <- replicateM(mkDphyLane(filter));

    function Bool            get_armed(DphyLane_ifc l) = l.armed;
    function DphyLaneState_t get_state(DphyLane_ifc l) = l.state;
    function Bool            get_sot(DphyLane_ifc l)   = l.sot;
    function Bool            get_eot(DphyLane_ifc l)   = l.eot;
    function Bool            get_esc(DphyLane_ifc l)   = l.esc;

    method Action lp(clk, data);
        i_clk.sample(clk);
        for(Integer l = 0; l < valueOf(n); l = l + 1)
            i_lanes[l].sample(data[l]);
    endmethod

    method Action settle(cycles);
        for(Integer l = 0; l < valueOf(n); l = l + 1)
            i_lanes[l].settle(cycles);
    endmethod

    method armed      = map(get_armed, i_lanes);
    method state      = map(get_state, i_lanes);
    method clk_hs     = i_clk.levels != lp_11;
    method sot        = map(get_sot, i_lanes);
    method eot        = map(get_eot, i_lanes);
    method esc        = map(get_esc, i_lanes);
    method clk_levels = i_clk.levels;
endmodule

endpackage
