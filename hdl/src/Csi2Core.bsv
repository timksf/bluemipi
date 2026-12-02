package Csi2Core;

import BuildVector :: *;
import ConfigReg :: *;
import FIFOF :: *;
import Vector :: *;

typedef struct {
    Bool                 enable;
    Bool                 bit_reverse;   //for a SERDES with the first bit in bit 7
    Bool                 lp_gate;       //lock only inside LP-signalled HS bursts
    UInt#(3)             lanes;         //active lanes, 1, 2 or 4 and at most n, other values use all n
    Vector#(4, UInt#(2)) lane_map;      //logical lane l is physical lane lane_map[l]
    Bit#(4)              invert;        //per physical lane, P and N swapped
} Csi2CoreSettings_t deriving(Bits, Eq, FShow);

typedef struct {
    Bit#(2)  vc;
    Bit#(6)  dt;
    Bit#(16) wc;                //word count of long packets, data field of short packets
    Bool     corrected;         //the header ECC corrected one bit
} Csi2Header_t deriving(Bits, Eq, FShow);

//data types, short packets are below 0x10
function Bool csi2_is_frame_start(Bit#(6) dt) = dt == 'h00;
function Bool csi2_is_frame_end(Bit#(6) dt)   = dt == 'h01;
function Bool csi2_is_long(Bit#(6) dt)        = dt >= 'h10;

typedef UInt#(TLog#(TAdd#(n, 1))) Csi2Count_t#(numeric type n);

typedef struct {
    Vector#(n, Bit#(8)) data;   //data[0] is the first byte
    Csi2Count_t#(n)     count;  //valid bytes from data[0], 1 to n
    Bool                last;
} Csi2Payload_t#(numeric type n) deriving(Bits, Eq, FShow);

//sync search state at a lane timeout, for debugging
typedef struct {
    Vector#(n, Bit#(32)) win;      //window per lane, bit 0 the earliest
    Vector#(n, Bool)     locked;   //lanes locked in the previous cycle
    Vector#(n, UInt#(3)) offs;     //their bit offsets
    Vector#(n, Bool)     armed;
    UInt#(16)            since;    //byte clocks since lane 0 was armed, saturating
} Csi2Timeout_t#(numeric type n) deriving(Bits, Eq, FShow);

typedef union tagged {
    Csi2Header_t        Header;         //every accepted header, long and short
    Csi2Payload_t#(n)   Payload;
    Bool                LongEnd;        //CRC matched
    Bit#(24)            EccError;       //uncorrectable header bytes {wc, di}
    void                LaneTimeout;    //some lanes locked without the others
    void                EotAbort;       //the burst ended inside a packet
    Vector#(n, Bit#(8)) Raw;            //mapped lane bytes while capturing
} Csi2Event_t#(numeric type n) deriving(Bits, Eq, FShow);

//header ECC, Hamming code over {wc hi, wc lo, di}
function Bit#(6) csi2_ecc(Bit#(24) d);
    Bit#(6) p = 0;
    p[0] = d[0] ^ d[1] ^ d[2] ^ d[4] ^ d[5] ^ d[7] ^ d[10] ^ d[11] ^ d[13] ^ d[16] ^ d[20] ^ d[21] ^ d[22] ^ d[23];
    p[1] = d[0] ^ d[1] ^ d[3] ^ d[4] ^ d[6] ^ d[8] ^ d[10] ^ d[12] ^ d[14] ^ d[17] ^ d[20] ^ d[21] ^ d[22] ^ d[23];
    p[2] = d[0] ^ d[2] ^ d[3] ^ d[5] ^ d[6] ^ d[9] ^ d[11] ^ d[12] ^ d[15] ^ d[18] ^ d[20] ^ d[21] ^ d[22];
    p[3] = d[1] ^ d[2] ^ d[3] ^ d[7] ^ d[8] ^ d[9] ^ d[13] ^ d[14] ^ d[15] ^ d[19] ^ d[20] ^ d[21] ^ d[23];
    p[4] = d[4] ^ d[5] ^ d[6] ^ d[7] ^ d[8] ^ d[9] ^ d[16] ^ d[17] ^ d[18] ^ d[19] ^ d[20] ^ d[22] ^ d[23];
    p[5] = d[10] ^ d[11] ^ d[12] ^ d[13] ^ d[14] ^ d[15] ^ d[16] ^ d[17] ^ d[18] ^ d[19] ^ d[21] ^ d[22] ^ d[23];
    return p;
endfunction

//error pattern of an ECC syndrome, zero for a flipped parity bit, Invalid for more than one wrong bit
function Maybe#(Bit#(24)) csi2_ecc_fix(Bit#(6) syndrome);
    Maybe#(Bit#(24)) r = tagged Invalid;
    if(syndrome == 0) r = tagged Valid 0;
    for(Integer i = 0; i < 24; i = i + 1) begin
        Bit#(24) e = 0;
        e[i] = 1;
        if(csi2_ecc(e) == syndrome) r = tagged Valid e;
    end
    for(Integer i = 0; i < 6; i = i + 1)
        if(syndrome == (1 << i)) r = tagged Valid 0;
    return r;
endfunction

//header with at most one wrong bit corrected, Invalid for more
function Maybe#(Csi2Header_t) csi2_header(Bit#(24) d, Bit#(6) syndrome);
    Maybe#(Csi2Header_t) r = tagged Invalid;
    if(csi2_ecc_fix(syndrome) matches tagged Valid .e) begin
        Bit#(24) x = d ^ e;
        r = tagged Valid Csi2Header_t {
            vc:        x[7:6],
            dt:        x[5:0],
            wc:        x[23:8],
            corrected: syndrome != 0
        };
    end
    return r;
endfunction

//CRC-16 x^16+x^12+x^5+1, LSB first, start value 0xFFFF
function Bit#(16) csi2_crc_byte(Bit#(16) crc, Bit#(8) b);
    for(Integer i = 0; i < 8; i = i + 1) begin
        Bit#(1) x = crc[0] ^ b[i];
        crc = crc >> 1;
        if(x == 1) crc = crc ^ 'h8408;
    end
    return crc;
endfunction

//bit offset of a zero byte followed by the sync byte, bit 0 the earliest
function Maybe#(UInt#(3)) csi2_find_sync(Bit#(24) w);
    Maybe#(UInt#(3)) r = tagged Invalid;
    for(Integer k = 7; k >= 0; k = k - 1) begin
        Bit#(8) zero = w[k + 7:k];
        Bit#(8) sync = w[k + 15:k + 8];
        if(zero == 0 && sync == 'hb8) r = tagged Valid fromInteger(k);
    end
    return r;
endfunction

//lock -> header assembly
typedef struct {
    Vector#(n, Bit#(8)) data;
    Bool                first;      //first word after the lanes aligned
} Csi2Word_t#(numeric type n) deriving(Bits, Eq, FShow);

typedef union tagged {
    void           AlignNone;
    Csi2Word_t#(n) AlignWord;
    void           AlignLost;       //the burst ended while aligned
} Csi2AlignSlot_t#(numeric type n) deriving(Bits, Eq, FShow);

//header assembly -> syndrome -> decode
typedef union tagged {
    void                       PktNone;
    Tuple2#(Bit#(24), Bit#(8)) PktHeader;   //{wc, di} and the ECC byte
    Tuple2#(Bit#(24), Bit#(6)) PktChecked;  //{wc, di} and the syndrome
    Vector#(n, Bit#(8))        PktBody;     //every word after the header
    Bool                       PktLost;     //the burst ended inside a packet, True inside its header
} Csi2PktSlot_t#(numeric type n) deriving(Bits, Eq, FShow);

typedef enum {
    ASM_IDLE,       //before the first packet and after a lost burst
    ASM_HEADER,
    ASM_BODY        //until the next packet starts
} Csi2AsmState_t deriving(Bits, Eq, FShow);

//decode -> CRC, a classified body word
typedef struct {
    Vector#(n, Bit#(8)) data;
    Bit#(n)             payload;    //payload bytes
    Maybe#(UInt#(2))    crc_lo;     //lane of the first CRC byte
    Maybe#(UInt#(2))    crc_hi;     //lane of the second CRC byte, ends the packet
    Bool                last;       //the last payload bytes
} Csi2BodyWord_t#(numeric type n) deriving(Bits, Eq, FShow);

typedef union tagged {
    void               DecNone;
    Csi2Event_t#(n)    DecEvent;    //Header, EccError or EotAbort
    Csi2BodyWord_t#(n) DecBody;
} Csi2DecSlot_t#(numeric type n) deriving(Bits, Eq, FShow);

//CRC -> output, the verdict follows a cycle after a payload word that ends its packet
typedef struct {
    Maybe#(Csi2Event_t#(n)) ev;
    Maybe#(Bool)            long_end;
} Csi2CrcSlot_t#(numeric type n) deriving(Bits, Eq, FShow);

Csi2CrcSlot_t#(n) csi2_crc_none = Csi2CrcSlot_t {
    ev:       tagged Invalid,
    long_end: tagged Invalid
};

(* always_ready *)
interface Csi2Core_ifc#(numeric type n);
    (* always_enabled *)
    method Action                     raw(Vector#(n, Bit#(8)) bytes);
    (* always_enabled *)
    method Action                     settings(Csi2CoreSettings_t s);
    (* always_enabled *)
    method Action                     armed(Vector#(n, Bool) a);    //per lane, inside an LP-signalled HS burst
    method Action                     capture_raw;                  //the next 1024 cycles also leave as Raw
    method Bool                       overflow;                     //an output word was dropped this cycle
    method Maybe#(Csi2Timeout_t#(n))  timeout;                      //only with snapshot
    interface FIFOF#(Csi2Event_t#(n)) out;
endinterface

/*
 * CSI-2 packet core in the byte clock, one deserialized byte per lane and cycle, the first bit in bit 0.
 * The stages are described in docs/receiver.md. The link cannot be stalled, so a full output drops the word.
 */
module mkCsi2Core#(Bool snapshot)(Csi2Core_ifc#(n));
    Integer lanes    = valueOf(n);
    Bool    lanes_ok = lanes == 1 || lanes == 2 || lanes == 4;
    if(!lanes_ok) errorM("mkCsi2Core: 1, 2 or 4 lanes");

    Wire#(Vector#(n, Bit#(8)))         w_raw      <- mkBypassWire;
    Wire#(Csi2CoreSettings_t)          w_settings <- mkBypassWire;
    Wire#(Vector#(n, Bool))            w_armed    <- mkBypassWire;
    PulseWire                          pw_capture <- mkPulseWire;

    //configuration, registered once
    Reg#(Bool)                         rg_enable  <- mkReg(False);
    Reg#(Bool)                         rg_lp_gate <- mkReg(False);
    Reg#(Vector#(n, Bool))             rg_lane_on <- mkReg(replicate(False));           //active logical lanes
    Reg#(UInt#(3))                     rg_lanes   <- mkReg(1);                          //number of active lanes

    //stages 1 and 2: input, sync search
    Reg#(Vector#(n, Bit#(8)))          rg_bytes   <- mkReg(replicate(0));
    Reg#(Vector#(n, Bool))             rg_arm1    <- mkReg(replicate(False));
    Reg#(Vector#(n, Bit#(24)))         rg_hist    <- mkReg(replicate(0));
    Reg#(Vector#(n, Bit#(32)))         rg_win     <- mkReg(replicate(0));
    Reg#(Vector#(n, Maybe#(UInt#(3)))) rg_found   <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(n, Bool))             rg_arm2    <- mkReg(replicate(False));

    //stage 3: lock and deskew
    Reg#(Vector#(n, Maybe#(UInt#(3)))) rg_lock    <- mkReg(replicate(tagged Invalid));  //sync offset
    Reg#(Vector#(n, Bool))             rg_early   <- mkReg(replicate(False));           //locked a byte before the slowest lane
    Reg#(Vector#(n, Bool))             rg_used    <- mkReg(replicate(False));           //the burst already delivered a packet
    Reg#(Bool)                         rg_locked <- mkReg(False);
    Reg#(Bool)                         rg_first   <- mkReg(False);
    Reg#(Bool)                         rg_waiting <- mkReg(False);
    Reg#(UInt#(16))                    rg_since   <- mkReg(0);
    Reg#(Csi2AlignSlot_t#(n))          rg_align   <- mkReg(tagged AlignNone);
    FIFOF#(Bit#(0))                    f_timeout  <- mkUGFIFOF1;                        //a timeout waiting for the output
    Reg#(Maybe#(Csi2Timeout_t#(n)))    rg_snap    <- mkReg(tagged Invalid);

    //stages 4 and 5: header assembly, syndrome
    Reg#(Csi2AsmState_t)               rg_asm     <- mkReg(ASM_IDLE);
    Reg#(Bit#(3))                      rg_hpos    <- mkReg(0);
    Reg#(Vector#(3, Bit#(8)))          rg_hdr     <- mkReg(replicate(0));
    Reg#(Csi2PktSlot_t#(n))            rg_pkt     <- mkReg(tagged PktNone);
    Reg#(Csi2PktSlot_t#(n))            rg_chk     <- mkReg(tagged PktNone);

    //stage 6: decode
    Reg#(Bool)                         rg_active  <- mkReg(False);
    Reg#(UInt#(17))                    rg_left    <- mkReg(0);                          //payload and CRC bytes to come
    Reg#(Maybe#(Bool))                 rg_release <- mkConfigReg(tagged Invalid);       //lanes back to the search, True after a complete packet
    Reg#(Csi2DecSlot_t#(n))            rg_dec     <- mkReg(tagged DecNone);

    //stage 7 and output
    Reg#(Bit#(16))                     rg_crc     <- mkReg(0);
    Reg#(Bit#(8))                      rg_crc_lo  <- mkReg(0);
    Reg#(Csi2CrcSlot_t#(n))            rg_crc_out <- mkReg(csi2_crc_none);
    Reg#(Maybe#(Bool))                 rg_end     <- mkReg(tagged Invalid);
    Reg#(UInt#(11))                    rg_capture <- mkReg(0);

    FIFOF#(Csi2Event_t#(n))            f_out      <- mkSizedFIFOF(4);
    RWire#(Csi2Event_t#(n))            w_emit     <- mkRWire;
    PulseWire                          pw_ovf     <- mkPulseWire;
    PulseWire                          pw_clash   <- mkPulseWire;
    RWire#(Csi2Timeout_t#(n))          w_snap     <- mkRWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_settings;
        //only allow min(built, supported, requested) lanes to be active
        UInt#(3) built     = fromInteger(lanes);
        UInt#(3) requested = w_settings.lanes;
        Bool     supported = requested == 1 || requested == 2 || requested == 4;
        UInt#(3) active    = supported && requested <= built ? requested : built;
        function Bool is_on(Integer l) = fromInteger(l) < active;
        rg_enable  <= w_settings.enable;
        rg_lp_gate <= w_settings.lp_gate;
        rg_lane_on <= genWith(is_on);
        rg_lanes   <= active;
    endrule

    //physical lane q with its polarity and bit order corrected
    function Bit#(8) correct_lane(Integer q);
        Bool    inverted = w_settings.invert[q] == 1;
        Bit#(8) b        = inverted ? ~w_raw[q] : w_raw[q];
        return w_settings.bit_reverse ? reverseBits(b) : b;
    endfunction

    //logical lane l, a lane mapped beyond the build reads as idle
    function t mapped(Vector#(n, t) physical, t idle, Integer l) provisos(Bits#(t, t_w));
        UInt#(2) q     = w_settings.lane_map[l];
        Bool     built = q <= fromInteger(lanes - 1);
        return built ? physical[q] : idle;
    endfunction

    //stage 1: lane map, polarity and bit order
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_input;
        rg_bytes <= genWith(mapped(genWith(correct_lane), 0));
        rg_arm1  <= genWith(mapped(w_armed, False));
    endrule

    function Bit#(32) window(Bit#(8) b, Bit#(24) hist) = { b, hist };
    function Bit#(24) newest(Bit#(32) win)             = win[31:8];

    //stage 2: sync search in the newest three bytes of a four byte window per lane
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_search;
        Vector#(n, Bit#(32)) win  = zipWith(window, rg_bytes, rg_hist);
        Vector#(n, Bit#(24)) hist = map(newest, win);
        rg_hist  <= hist;
        rg_win   <= win;
        rg_found <= map(csi2_find_sync, hist);
        rg_arm2  <= rg_arm1;
    endrule

    //with LP gating a lane locks once per burst
    function Maybe#(UInt#(3)) find_lock(Integer l);
        Bool may_lock = !rg_lp_gate || (rg_arm2[l] && !rg_used[l]);
        Bool new_lock = rg_lane_on[l] && may_lock && !isValid(rg_lock[l]);
        return new_lock ? rg_found[l] : rg_lock[l];
    endfunction

    //the byte after the sync is at bit k + 16 one cycle after locking, or k + 8 for an early lane
    function Bit#(8) aligned_byte(Integer l);
        Bit#(5) k    = zeroExtend(pack(fromMaybe(0, rg_lock[l])));
        Bit#(5) skip = rg_early[l] ? 8 : 16;
        Bit#(8) b    = (rg_win[l] >> (k + skip))[7:0];
        return rg_lane_on[l] ? b : 0;
    endfunction

    function Bool lane_locked (Bool on,     Maybe#(UInt#(3)) lock) = on && isValid(lock);
    function Bool lane_missing(Bool on,     Maybe#(UInt#(3)) lock) = on && !isValid(lock);
    function Bool lane_silent (Bool on,     Bool arm)              = on && !arm;
    function Bool next_used   (Bool done,   Bool arm, Bool used)   = arm && (used || done);

    //stage 3, searching: collect locks until every active lane has one
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_find_locks (!rg_locked);
        Vector#(n, Maybe#(UInt#(3))) lock = genWith(find_lock);

        //lock acquisition starts with the first lane that locks and times out after one additional byte clock
        //lanes either lock in cycle N or N+1. If not all lock in N, then those locking in N are marked early
        Bool some_locked  = any(id, zipWith(lane_locked,  rg_lane_on, lock));
        Bool some_missing = any(id, zipWith(lane_missing, rg_lane_on, lock));
        Bool partial      = some_missing && some_locked;
        Bool timeout      = partial && rg_waiting;
        Bool restart      = !rg_enable || timeout;
        Bool complete     = !some_missing && !restart;

        rg_align   <= tagged AlignNone;
        rg_locked  <= complete;
        rg_first   <= complete;
        rg_waiting <= partial && !restart;
        rg_lock    <= restart  ? replicate(tagged Invalid) : lock;
        rg_early   <= complete ? map(isValid, rg_lock)     : replicate(False);

        //lanes may be in use already during an HS burst, so do not lock again
        rg_used    <= zipWith(next_used(False), rg_arm2, rg_used);

        if(timeout && f_timeout.notFull) 
            f_timeout.enq(0);

        //snapshot state when timeout occurs for debug
        if(timeout && snapshot) 
            w_snap.wset(Csi2Timeout_t {
                win:    rg_win,
                locked: map(isValid,        rg_lock),
                offs:   map(fromMaybe(0),   rg_lock),
                armed:  rg_arm2,
                since:  rg_since
            });
    endrule

    //stage 3, aligned: one word per cycle until the decoder releases the lanes or the burst ends
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_data (rg_locked);
        //lanes can be lost during a burst, indicated by the LP state machine
        //lanes can only be lost when the LP state machine is used
        Bool some_silent = any(id, zipWith(lane_silent, rg_lane_on, rg_arm2));
        Bool lost        = rg_lp_gate && some_silent;

        //a lane is released either when its packet finished or an ECC error occurred down the line
        Bool released    = isValid(rg_release);
        Bool packet_done = rg_release == tagged Valid True;

        //a byte is somewhere in the rg_win with the bit offset determined during lock acquisition
        Csi2Word_t#(n) word = Csi2Word_t {
            data:  genWith(aligned_byte),
            first: rg_first
        };
        rg_align <= lost ? tagged AlignLost : tagged AlignWord word;
        rg_first <= False;
        rg_used  <= zipWith(next_used(packet_done), rg_arm2, rg_used);

        if(!rg_enable || lost || released) begin
            rg_locked  <= False;
            rg_lock    <= replicate(tagged Invalid);
            rg_early   <= replicate(False);
        end
    endrule

    //lane timeout debugging
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_timeout;
        rg_snap <= w_snap.wget;
        if(!rg_arm2[0])               rg_since <= 0;
        else if(rg_since != maxBound) rg_since <= rg_since + 1;
    endrule

    //header bytes with a word of the active lanes inserted at pos
    function Vector#(4, Bit#(8)) put_header(Vector#(3, Bit#(8)) hdr, Bit#(3) pos, Vector#(n, Bit#(8)) data);
        Vector#(4, Bit#(8)) h = append(hdr, vec(0));
        for(Integer i = 0; i < lanes; i = i + 1)
            if(rg_lane_on[i]) h[pos + fromInteger(i)] = data[i];
        return h;
    endfunction

    //stage 4: header assembly, the header ends on a word boundary because the lane count divides 4
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_assemble;
        Csi2PktSlot_t#(n) out  = tagged PktNone;
        Csi2AsmState_t    next = rg_asm;
        //packet processing FSM, aborts if alignment is lost
        case(rg_align) matches
            tagged AlignWord .w &&& (w.first || rg_asm == ASM_HEADER): begin
                //assemble header from active lanes
                Bit#(3)             pos      = w.first ? 0 : rg_hpos;
                Bit#(3)             next_pos = pos + pack(rg_lanes);
                Bool                complete = next_pos == 4;
                Vector#(4, Bit#(8)) h        = put_header(rg_hdr, pos, w.data);
                rg_hdr  <= take(h); //only need assembly storage for at  most 3 header bytes
                rg_hpos <= next_pos;
                next = complete ? ASM_BODY : ASM_HEADER;
                if(complete) out = tagged PktHeader tuple2({ h[2], h[1], h[0] }, h[3]);
            end
            tagged AlignWord .w &&& (rg_asm == ASM_BODY): out = tagged PktBody w.data;
            tagged AlignLost: begin
                if(rg_asm != ASM_IDLE) out = tagged PktLost (rg_asm == ASM_HEADER);
                next = ASM_IDLE;
            end
        endcase
        rg_asm <= rg_enable ? next : ASM_IDLE;
        rg_pkt <= out;
    endrule

    //stage 5: ECC syndrome
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_syndrome;
        if(rg_pkt matches tagged PktHeader { .d, .ecc }) rg_chk <= tagged PktChecked tuple2(d, csi2_ecc(d) ^ ecc[5:0]);
        else                                             rg_chk <= rg_pkt;
    endrule

    function Maybe#(UInt#(2)) lane_of(Vector#(n, Bool) hit);
        Maybe#(UInt#(2)) r = tagged Invalid;
        for(Integer i = 0; i < lanes; i = i + 1)
            if(hit[i]) r = tagged Valid fromInteger(i);
        return r;
    endfunction

    //body word when left payload and CRC bytes are to come, the last two bytes are the CRC
    function Csi2BodyWord_t#(n) body_word(Vector#(n, Bit#(8)) data, UInt#(17) left);
        UInt#(17) width = zeroExtend(rg_lanes);
        function Bool is_payload(Integer i) = rg_lane_on[i] && left >  fromInteger(i) + 2;
        function Bool is_crc_lo(Integer i)  = rg_lane_on[i] && left == fromInteger(i) + 2;
        function Bool is_crc_hi(Integer i)  = rg_lane_on[i] && left == fromInteger(i) + 1;
        Vector#(n, Bool) payload = genWith(is_payload);
        return Csi2BodyWord_t {
            data:    data,
            payload: pack(payload),
            crc_lo:  lane_of(genWith(is_crc_lo)),
            crc_hi:  lane_of(genWith(is_crc_hi)),
            last:    left <= width + 2
        };
    endfunction

    //stage 6: header verdict, then each body word against the remaining byte count
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_decode;
        Csi2DecSlot_t#(n) out    = tagged DecNone;
        Maybe#(Bool)      rel    = tagged Invalid;
        Bool              active = rg_active;
        UInt#(17)         left   = rg_left;
        case(rg_chk) matches
            tagged PktChecked { .d, .syndrome }: begin
                if(csi2_header(d, syndrome) matches tagged Valid .h) begin
                    Bool is_long = csi2_is_long(h.dt);
                    out    = tagged DecEvent tagged Header h;
                    active = is_long;
                    left   = unpack(zeroExtend(h.wc)) + 2;
                    if(!is_long) rel = tagged Valid True;
                end else begin
                    out = tagged DecEvent tagged EccError d;
                    rel = tagged Valid False;
                end
            end
            tagged PktBody .data &&& rg_active: begin
                Csi2BodyWord_t#(n) word        = body_word(data, rg_left);
                Bool               packet_ends = isValid(word.crc_hi);
                out  = tagged DecBody word;
                left = satMinus(Sat_Zero, rg_left, zeroExtend(rg_lanes));
                if(packet_ends) begin
                    active = False;
                    rel    = tagged Valid True;
                end
            end
            tagged PktLost .in_hdr &&& (rg_active || in_hdr): begin
                out    = tagged DecEvent tagged EotAbort;
                active = False;
            end
        endcase
        rg_active  <= rg_enable && active;
        rg_left    <= left;
        rg_release <= rel;
        rg_dec     <= out;
    endrule

    //stage 7: payload CRC, compared when its second byte arrives
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_crc;
        Csi2CrcSlot_t#(n) out = csi2_crc_none;
        Bit#(16)          crc = rg_crc;
        Bit#(8)           lo  = rg_crc_lo;
        case(rg_dec) matches
            tagged DecEvent .e: begin
                out.ev = tagged Valid e;
                crc    = 'hffff;
            end
            tagged DecBody .b: begin
                Csi2Count_t#(n) count   = 0;
                Maybe#(Bool)    verdict = tagged Invalid;
                for(Integer i = 0; i < lanes; i = i + 1) begin
                    if(b.payload[i] == 1) begin
                        crc   = csi2_crc_byte(crc, b.data[i]);
                        count = count + 1;
                    end
                end
                if(b.crc_lo matches tagged Valid .i) lo      = b.data[i];
                if(b.crc_hi matches tagged Valid .i) verdict = tagged Valid ({ b.data[i], lo } == crc);

                if(count != 0) begin
                    Csi2Payload_t#(n) payload = Csi2Payload_t {
                        data:  b.data,
                        count: count,
                        last:  b.last
                    };
                    out.ev       = tagged Valid tagged Payload payload;
                    out.long_end = verdict;
                end else if(verdict matches tagged Valid .ok) begin
                    out.ev = tagged Valid tagged LongEnd ok;
                end
            end
        endcase
        rg_crc     <= crc;
        rg_crc_lo  <= lo;
        rg_crc_out <= out;
    endrule

    //a CRC verdict held back by the last payload word, the slot after a packet end is always empty
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_end;
        rg_end <= rg_crc_out.long_end;
        if(isValid(rg_end) && isValid(rg_crc_out.ev)) pw_clash.send;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_capture;
        if(pw_capture)           rg_capture <= 1024;
        else if(rg_capture != 0) rg_capture <= rg_capture - 1;
    endrule

    //output in priority order
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_out;
        Maybe#(Csi2Event_t#(n)) ev = tagged Invalid;
        if(rg_end matches tagged Valid .ok) begin
            ev = tagged Valid tagged LongEnd ok;
        end else if(isValid(rg_crc_out.ev)) begin
            ev = rg_crc_out.ev;
        end else if(f_timeout.notEmpty) begin
            ev = tagged Valid tagged LaneTimeout;
            f_timeout.deq;
        end else if(rg_capture != 0) begin
            ev = tagged Valid tagged Raw rg_bytes;
        end
        if(ev matches tagged Valid .x) w_emit.wset(x);
    endrule

    Bool dropped = isValid(w_emit.wget) && !f_out.notFull;

    rule r_enq (w_emit.wget matches tagged Valid .x &&& f_out.notFull);
        f_out.enq(x);
    endrule

    rule r_overflow (dropped || pw_clash);
        pw_ovf.send;
    endrule

    method Action raw(bytes);
        w_raw <= bytes;
    endmethod

    method Action settings(s);
        w_settings <= s;
    endmethod

    method Action armed(a);
        w_armed <= a;
    endmethod

    method Action capture_raw;
        pw_capture.send;
    endmethod

    method overflow = pw_ovf;
    method timeout  = rg_snap;
    interface out   = f_out;
endmodule

endpackage
