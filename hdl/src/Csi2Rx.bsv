package Csi2Rx;

import ConfigReg :: *;
import FIFOF :: *;
import Vector :: *;

/*
 * MIPI CSI-2 receiver core for up to n data lanes (1, 2 or 4), in the byte clock (HS clock / 4). The first
 * cfg.lanes of them are used (1, 2 or 4, at most n; other values use all n), so one build serves sensors with
 * fewer lanes.
 * Each cycle takes one deserialized byte per lane (first received bit in bit 0). A lane locks on the
 * sync byte 0xB8 directly after a zero byte at any bit offset. With LP gating a lane may only lock while
 * its D-PHY lane is in an HS burst (armed) and only once per burst; without it the search runs freely.
 * When all lanes lock within one byte clock of each other, merged words of n bytes (lane 0 first) feed the
 * packet decoder. An uncorrectable header, a lane that does not lock in time, the end of a packet given by
 * its word count or (with LP gating) the end of the burst return the lanes to the search. Results leave as
 * Csi2Out_t; the consumer cannot stall the link, a full output drops the word and pulses overflow.
 */
typedef struct {
    Bool                 enable;
    Bool                 bit_reverse;   //reverse the bit order of each raw byte, for a SERDES with the first bit in bit 7
    Bool                 lp_gate;       //lock only inside LP-signalled HS bursts
    UInt#(3)             lanes;         //active lanes: 1, 2 or 4
    Vector#(4, UInt#(2)) lane_map;      //logical lane l is physical lane lane_map[l]
    Bit#(4)              invert;        //per physical lane: P and N swapped on the board, HS bits inverted
} Csi2CoreCfg_t deriving(Bits, Eq, FShow);

typedef struct {
    Bit#(2)  vc;
    Bit#(6)  dt;
    Bit#(16) wc;                //word count of long packets, data field of short packets
    Bool     corrected;         //the header ECC corrected one bit
} Csi2Header_t deriving(Bits, Eq, FShow);

typedef UInt#(TLog#(TAdd#(n, 1))) Csi2Count_t#(numeric type n);

typedef struct {
    Vector#(n, Bit#(8)) data;   //data[0] is the first byte
    Csi2Count_t#(n)     count;  //valid bytes from data[0], 1 to n
    Bool                last;
} Csi2Payload_t#(numeric type n) deriving(Bits, Eq, FShow);

//state of the sync search when a lane timeout fires, for debugging
typedef struct {
    Vector#(n, Bit#(32))  win;      //raw window per lane, bit 0 the earliest, current byte in 31:24
    Vector#(n, Bool)      locked;   //lanes locked in the previous cycle
    Vector#(n, UInt#(3))  offs;     //their bit offsets
    Vector#(n, Bool)      armed;
    UInt#(16)             since;    //byte clocks since lane 0 was armed, saturating
} Csi2Timeout_t#(numeric type n) deriving(Bits, Eq, FShow);

typedef union tagged {
    Csi2Header_t        Header;     //every accepted header, long and short
    Csi2Payload_t#(n)   Payload;
    Bool                LongEnd;    //CRC matched
    Bit#(24)            EccError;   //uncorrectable header bytes {wc, di}
    void                LaneTimeout;    //some lanes locked without the others, details on timeout with snapshot
    void                EotAbort;   //the burst ended inside a packet
    Vector#(n, Bit#(8)) Raw;        //raw lane bytes for the capture buffer
} Csi2Out_t#(numeric type n) deriving(Bits, Eq, FShow);

//CSI-2 header ECC, Hamming code over {wc hi, wc lo, di}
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

//error pattern for an ECC syndrome, Invalid when more than one bit is wrong; a flipped parity bit leaves the data intact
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

//CRC-16 x^16+x^12+x^5+1, LSB first, start value 0xFFFF
function Bit#(16) csi2_crc_byte(Bit#(16) crc, Bit#(8) b);
    for(Integer i = 0; i < 8; i = i + 1) begin
        Bit#(1) x = crc[0] ^ b[i];
        crc = crc >> 1;
        if(x == 1) crc = crc ^ 'h8408;
    end
    return crc;
endfunction

//bit offset of a zero byte followed by the sync byte in {cur, prev, prev2}, bit 0 the earliest
function Maybe#(UInt#(3)) csi2_find_sync(Bit#(24) w);
    Maybe#(UInt#(3)) r = tagged Invalid;
    for(Integer k = 7; k >= 0; k = k - 1) begin
        Bit#(8) zero = w[k + 7:k];
        Bit#(8) sync = w[k + 15:k + 8];
        if(zero == 0 && sync == 'hb8) r = tagged Valid fromInteger(k);
    end
    return r;
endfunction


//lock stage -> header assembly: aligned words in lane order, or the end of the burst while aligned
typedef struct {
    Vector#(n, Bit#(8)) data;
    Bool                first;      //the first word after the lanes aligned
} Csi2Word_t#(numeric type n) deriving(Bits, Eq, FShow);

typedef union tagged {
    void           AlignNone;
    Csi2Word_t#(n) AlignWord;
    void           AlignLost;
} Csi2AlignSlot_t#(numeric type n) deriving(Bits, Eq, FShow);

//header assembly -> syndrome -> decode
typedef union tagged {
    void                       PktNone;
    Tuple2#(Bit#(24), Bit#(8)) PktHeader;   //{wc, di} and the ECC byte
    Tuple2#(Bit#(24), Bit#(6)) PktChecked;  //{wc, di} and the syndrome
    Vector#(n, Bit#(8))        PktBody;     //every word after the header, the decoder knows the length
    Bool                       PktLost;     //the burst ended inside a packet, True: inside its header
} Csi2PktSlot_t#(numeric type n) deriving(Bits, Eq, FShow);

//decode -> CRC: the bytes of a body word classified
typedef struct {
    Vector#(n, Bit#(8)) data;
    Bit#(n)             payload;    //payload bytes
    Maybe#(UInt#(2))    crc_lo;     //lane of the first CRC byte
    Maybe#(UInt#(2))    crc_hi;     //lane of the second CRC byte, the packet ends
    Bool                last;       //the last payload bytes
} Csi2BodyWord_t#(numeric type n) deriving(Bits, Eq, FShow);

typedef union tagged {
    void              DecNone;
    Csi2Out_t#(n)     DecEvent;     //Header, EccError or EotAbort
    Csi2BodyWord_t#(n) DecBody;
} Csi2DecSlot_t#(numeric type n) deriving(Bits, Eq, FShow);

//CRC -> output: a payload word can end its packet, the CRC verdict then follows a cycle later
typedef struct {
    Maybe#(Csi2Out_t#(n)) ev;
    Maybe#(Bool)          long_end;
} Csi2CrcSlot_t#(numeric type n) deriving(Bits, Eq, FShow);

(* always_ready *)
interface Csi2Core_ifc#(numeric type n);
    (* always_enabled *)
    method Action raw(Vector#(n, Bit#(8)) bytes);
    (* always_enabled *)
    method Action cfg(Csi2CoreCfg_t c);
    (* always_enabled *)
    method Action armed(Vector#(n, Bool) a);    //per lane, inside an LP-signalled HS burst
    method Action capture_raw;                  //the next 1024 cycles also leave as Raw
    method Bool   overflow;                     //an output word was dropped this cycle
    method Bool   hunting;
    method Maybe#(Csi2Timeout_t#(n)) timeout;   //sync search state at a lane timeout, only with snapshot
    interface FIFOF#(Csi2Out_t#(n)) out;
endinterface

//snapshot builds the lane timeout debug snapshot (raw windows and lock state), otherwise timeout stays Invalid
module mkCsi2Core#(Bool snapshot)(Csi2Core_ifc#(n));
    if(valueOf(n) != 1 && valueOf(n) != 2 && valueOf(n) != 4)
        errorM("mkCsi2Core: 1, 2 or 4 lanes");

    Integer lanes = valueOf(n);

    Wire#(Vector#(n, Bit#(8)))         w_raw      <- mkBypassWire;
    Wire#(Csi2CoreCfg_t)               w_cfg      <- mkBypassWire;
    Wire#(Vector#(n, Bool))            w_armed    <- mkBypassWire;
    PulseWire                          pw_capture <- mkPulseWire;

    //configuration, registered once
    Reg#(Bool)                         rg_enable  <- mkReg(False);
    Reg#(Bool)                         rg_lp_gate <- mkReg(False);
    Reg#(Vector#(n, Bool))             rg_on      <- mkReg(replicate(False));  //logical lane active
    Reg#(UInt#(3))                     rg_m       <- mkReg(1);                 //active lanes

    //stage 1: input, stage 2: sync search
    Reg#(Vector#(n, Bit#(8)))          rg_bytes   <- mkReg(replicate(0));
    Reg#(Vector#(n, Bool))             rg_arm1    <- mkReg(replicate(False));
    Reg#(Vector#(n, Bit#(24)))         rg_hist    <- mkReg(replicate(0));
    Reg#(Vector#(n, Bit#(32)))         rg_win     <- mkReg(replicate(0));
    Reg#(Vector#(n, Maybe#(UInt#(3)))) rg_found   <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(n, Bool))             rg_arm2    <- mkReg(replicate(False));

    //stage 3: lock and deskew; per lane the sync offset, whether it locked a byte before the slowest lane and
    //whether its burst already delivered a packet
    Reg#(Vector#(n, Maybe#(UInt#(3)))) rg_lock    <- mkReg(replicate(tagged Invalid));
    Reg#(Vector#(n, Bool))             rg_early   <- mkReg(replicate(False));
    Reg#(Vector#(n, Bool))             rg_used    <- mkReg(replicate(False));
    Reg#(Bool)                         rg_aligned <- mkReg(False);
    Reg#(Bool)                         rg_first   <- mkReg(False);
    Reg#(Bool)                         rg_waiting <- mkReg(False);
    Reg#(UInt#(16))                    rg_since   <- mkReg(0);
    Reg#(Csi2AlignSlot_t#(n))          rg_align   <- mkReg(tagged AlignNone);
    FIFOF#(Bit#(0))                    f_timeout  <- mkUGFIFOF1;       //a lane timeout waiting for the output
    Reg#(Maybe#(Csi2Timeout_t#(n)))    rg_snap    <- mkReg(tagged Invalid);

    //stage 4: header assembly, stage 5: syndrome
    Reg#(Bool)                         rg_in_hdr  <- mkReg(False);
    Reg#(Bool)                         rg_in_body <- mkReg(False);
    Reg#(Bit#(3))                      rg_hpos    <- mkReg(0);
    Reg#(Vector#(3, Bit#(8)))          rg_hdr     <- mkReg(replicate(0));
    Reg#(Csi2PktSlot_t#(n))            rg_pkt     <- mkReg(tagged PktNone);
    Reg#(Csi2PktSlot_t#(n))            rg_chk     <- mkReg(tagged PktNone);

    //stage 6: decode; the release returns the lanes to the search, True once a packet completed
    Reg#(Bool)                         rg_active  <- mkReg(False);
    Reg#(UInt#(17))                    rg_left    <- mkReg(0);       //payload and CRC bytes still to come
    Reg#(Maybe#(Bool))                 rg_release <- mkConfigReg(tagged Invalid);  //feedback into stage 3, read before written
    Reg#(Csi2DecSlot_t#(n))            rg_dec     <- mkReg(tagged DecNone);

    //stage 7: CRC, then the output with the debug events
    Reg#(Bit#(16))                     rg_crc     <- mkReg(0);
    Reg#(Bit#(8))                      rg_crc_lo  <- mkReg(0);
    Reg#(Csi2CrcSlot_t#(n))            rg_crcd    <- mkReg(Csi2CrcSlot_t { ev: tagged Invalid, long_end: tagged Invalid });
    Reg#(Maybe#(Bool))                 rg_end     <- mkReg(tagged Invalid);
    Reg#(UInt#(11))                    rg_capture <- mkReg(0);

    FIFOF#(Csi2Out_t#(n))              f_out      <- mkSizedFIFOF(4);
    RWire#(Csi2Out_t#(n))              w_emit     <- mkRWire;
    PulseWire                          pw_ovf     <- mkPulseWire;
    PulseWire                          pw_clash   <- mkPulseWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_cfg;
        UInt#(3)         m  = w_cfg.lanes;
        UInt#(3)         mx = fromInteger(lanes);
        UInt#(3)         a  = (m == 1 || m == 2 || m == 4) && m <= mx ? m : mx;
        Vector#(n, Bool) on = newVector;
        for(Integer l = 0; l < lanes; l = l + 1)
            on[l] = fromInteger(l) < a;
        rg_enable  <= w_cfg.enable;
        rg_lp_gate <= w_cfg.lp_gate;
        rg_on      <= on;
        rg_m       <= a;
    endrule

    //stage 1: logical lane l from physical lane lane_map[l], polarity and bit order; lanes beyond the build read as idle
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_input;
        Vector#(n, Bit#(8)) bytes = newVector;
        Vector#(n, Bool)    arm   = newVector;
        for(Integer l = 0; l < lanes; l = l + 1) begin
            Bit#(8) b = 0;
            Bool    a = False;
            for(Integer q = 0; q < lanes; q = q + 1)
                if(w_cfg.lane_map[l] == fromInteger(q)) begin
                    b = w_cfg.invert[q] == 1 ? ~w_raw[q] : w_raw[q];
                    a = w_armed[q];
                end
            bytes[l] = w_cfg.bit_reverse ? reverseBits(b) : b;
            arm[l]   = a;
        end
        rg_bytes <= bytes;
        rg_arm1  <= arm;
    endrule

    function Bit#(24) older(Bit#(32) w) = w[31:8];

    //stage 2: a window of four bytes per lane and the sync position in its three older bytes
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_search;
        Vector#(n, Bit#(32))         win   = newVector;
        Vector#(n, Maybe#(UInt#(3))) found = newVector;
        for(Integer l = 0; l < lanes; l = l + 1) begin
            win[l]   = { rg_bytes[l], rg_hist[l] };
            found[l] = csi2_find_sync(win[l][31:8]);
        end
        rg_hist  <= map(older, win);
        rg_win   <= win;
        rg_found <= found;
        rg_arm2  <= rg_arm1;
    endrule

    //stage 3: the lanes lock on their sync, all within a byte of each other, and deliver aligned words until the
    //decoder releases them, the burst ends or a lane times out; the only loop is the release from stage 6
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lock;
        Vector#(n, Maybe#(UInt#(3))) lock  = rg_lock;
        Vector#(n, Bool)             early = rg_early;
        Vector#(n, Bool)             used  = rg_used;
        Vector#(n, Bool)             arm   = rg_arm2;
        Vector#(n, Bit#(8))          word  = newVector;
        Bool                         lost  = False;
        Bool                         any   = False;
        Bool                         all   = True;

        //the byte after the sync is at bit k+16 one cycle after locking, a byte earlier for an early lane
        for(Integer l = 0; l < lanes; l = l + 1) begin
            Bit#(5) sh = rg_early[l] ? 8 : 16;
            word[l] = rg_on[l] ? (rg_win[l] >> (zeroExtend(pack(fromMaybe(0, rg_lock[l]))) + sh))[7:0] : 0;
            if(rg_on[l] && !arm[l]) lost = True;
            if(!arm[l]) used[l] = False;
            if(rg_aligned && rg_release == tagged Valid True && arm[l]) used[l] = True;
        end
        lost = lost && rg_aligned && rg_lp_gate;

        //search: a lane may lock while armed and not used up, or always without LP gating
        for(Integer l = 0; l < lanes; l = l + 1) begin
            Bool may = rg_on[l] && (!rg_lp_gate || (arm[l] && !used[l]));
            if(!isValid(lock[l]) && may) lock[l] = rg_found[l];
            if(rg_on[l] && isValid(lock[l]))  any = True;
            if(rg_on[l] && !isValid(lock[l])) all = False;
        end
        Bool timeout = !rg_aligned && !all && any && rg_waiting;
        Bool clear   = !rg_enable || lost || timeout || (rg_aligned && isValid(rg_release));

        if(timeout && f_timeout.notFull) f_timeout.enq(0);
        rg_snap <= snapshot && timeout ? tagged Valid Csi2Timeout_t { win: rg_win, locked: map(isValid, rg_lock), offs: map(fromMaybe(0), rg_lock), armed: arm, since: rg_since } : tagged Invalid;

        if(rg_aligned) begin
            lock  = rg_lock;
            early = rg_early;
        end else if(all) begin
            early = map(isValid, rg_lock);
        end
        if(clear) begin
            lock  = replicate(tagged Invalid);
            early = replicate(False);
        end

        if(lost)            rg_align <= tagged AlignLost;
        else if(rg_aligned) rg_align <= tagged AlignWord Csi2Word_t { data: word, first: rg_first };
        else                rg_align <= tagged AlignNone;

        rg_aligned <= !clear && (rg_aligned || all);
        rg_first   <= !clear && !rg_aligned && all;
        rg_waiting <= !clear && !rg_aligned && !all && any;
        rg_since   <= !arm[0] ? 0 : (rg_since == maxBound ? rg_since : rg_since + 1);
        rg_lock    <= lock;
        rg_early   <= early;
        rg_used    <= used;
    endrule

    //stage 4: the first 4 bytes after the sync are the header, it ends on a word boundary because the lane count divides 4
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_assemble;
        Csi2PktSlot_t#(n) out = tagged PktNone;
        Bool              hdr = rg_in_hdr;
        Bool              body = rg_in_body;
        Bit#(3)           pos = rg_hpos;
        case(rg_align) matches
            tagged AlignWord .w &&& (w.first || rg_in_hdr): begin
                Vector#(4, Bit#(8)) h = append(rg_hdr, cons(0, nil));
                Bit#(3)             p = w.first ? 0 : rg_hpos;
                for(Integer i = 0; i < lanes; i = i + 1)
                    if(rg_on[i]) h[p + fromInteger(i)] = w.data[i];
                rg_hdr <= take(h);
                pos     = p + pack(rg_m);
                hdr     = pos != 4;
                body    = pos == 4;
                if(pos == 4) out = tagged PktHeader tuple2({ h[2], h[1], h[0] }, h[3]);
            end
            tagged AlignWord .w &&& rg_in_body: out = tagged PktBody w.data;
            tagged AlignLost: begin
                if(rg_in_hdr || rg_in_body) out = tagged PktLost rg_in_hdr;
                hdr  = False;
                body = False;
            end
        endcase
        rg_in_hdr  <= rg_enable && hdr;
        rg_in_body <= rg_enable && body;
        rg_hpos    <= pos;
        rg_pkt     <= out;
    endrule

    //stage 5: ECC syndrome of the header
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_syndrome;
        if(rg_pkt matches tagged PktHeader { .d, .ecc }) rg_chk <= tagged PktChecked tuple2(d, csi2_ecc(d) ^ ecc[5:0]);
        else                                             rg_chk <= rg_pkt;
    endrule

    //stage 6: header verdict, then each body word against the remaining byte count (payload, CRC low, CRC high)
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_decode;
        Csi2DecSlot_t#(n) out     = tagged DecNone;
        Maybe#(Bool)      rel     = tagged Invalid;
        Bool              active  = rg_active;
        UInt#(17)         left    = rg_left;
        UInt#(17)         m       = zeroExtend(rg_m);
        case(rg_chk) matches
            tagged PktChecked { .d, .syndrome }: begin
                if(csi2_ecc_fix(syndrome) matches tagged Valid .e) begin
                    Bit#(24) x = d ^ e;
                    out    = tagged DecEvent tagged Header Csi2Header_t { vc: x[7:6], dt: x[5:0], wc: x[23:8], corrected: syndrome != 0 };
                    active = x[5:0] >= 'h10;
                    left   = unpack(zeroExtend(x[23:8])) + 2;
                    if(!active) rel = tagged Valid True;
                end else begin
                    out     = tagged DecEvent tagged EccError d;
                    rel = tagged Valid False;
                end
            end
            tagged PktBody .data &&& rg_active: begin
                Bit#(n)          payload = 0;
                Maybe#(UInt#(2)) lo      = tagged Invalid;
                Maybe#(UInt#(2)) hi      = tagged Invalid;
                for(Integer i = 0; i < lanes; i = i + 1) begin
                    UInt#(17) k = fromInteger(i);
                    if(rg_on[i] && rg_left > k + 2)  payload[i] = 1;
                    if(rg_on[i] && rg_left == k + 2) lo = tagged Valid fromInteger(i);
                    if(rg_on[i] && rg_left == k + 1) hi = tagged Valid fromInteger(i);
                end
                out  = tagged DecBody Csi2BodyWord_t { data: data, payload: payload, crc_lo: lo, crc_hi: hi, last: rg_left <= m + 2 };
                left = rg_left > m ? rg_left - m : 0;
                if(isValid(hi)) begin
                    active  = False;
                    rel = tagged Valid True;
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

    //stage 7: CRC over the payload bytes, compared when its second byte arrives
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_crc;
        Csi2CrcSlot_t#(n) out = Csi2CrcSlot_t { ev: tagged Invalid, long_end: tagged Invalid };
        Bit#(16)          crc = rg_crc;
        Bit#(8)           lo  = rg_crc_lo;
        case(rg_dec) matches
            tagged DecEvent .e: begin
                out.ev = tagged Valid e;
                crc       = 'hffff;
            end
            tagged DecBody .b: begin
                Csi2Count_t#(n) count = 0;
                for(Integer i = 0; i < lanes; i = i + 1)
                    if(b.payload[i] == 1) begin
                        crc   = csi2_crc_byte(crc, b.data[i]);
                        count = count + 1;
                    end
                if(b.crc_lo matches tagged Valid .i) lo = b.data[i];
                Maybe#(Bool) verdict = tagged Invalid;
                if(b.crc_hi matches tagged Valid .i) verdict = tagged Valid ({ b.data[i], lo } == crc);
                if(count != 0) begin
                    out.ev    = tagged Valid tagged Payload Csi2Payload_t { data: b.data, count: count, last: b.last };
                    out.long_end = verdict;
                end else if(verdict matches tagged Valid .ok) begin
                    out.ev = tagged Valid tagged LongEnd ok;
                end
            end
        endcase
        rg_crc    <= crc;
        rg_crc_lo <= lo;
        rg_crcd   <= out;
    endrule

    //output: a held CRC verdict first (the slot after a packet end is always empty), then the stream, then timeouts and raw bytes
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_out;
        Maybe#(Csi2Out_t#(n)) e = rg_crcd.ev;
        if(rg_end matches tagged Valid .ok) begin
            e = tagged Valid tagged LongEnd ok;
            if(isValid(rg_crcd.ev)) pw_clash.send;
        end
        if(!isValid(e) && f_timeout.notEmpty) begin
            e = tagged Valid tagged LaneTimeout;
            f_timeout.deq;
        end
        if(!isValid(e) && rg_capture != 0) e = tagged Valid tagged Raw rg_bytes;
        if(e matches tagged Valid .x) w_emit.wset(x);
        rg_end <= rg_crcd.long_end;

        if(pw_capture)           rg_capture <= 1024;
        else if(rg_capture != 0) rg_capture <= rg_capture - 1;
    endrule

    rule r_enq (w_emit.wget matches tagged Valid .x &&& f_out.notFull);
        f_out.enq(x);
    endrule

    rule r_overflow ((isValid(w_emit.wget) && !f_out.notFull) || pw_clash);
        pw_ovf.send;
    endrule

    method Action raw(bytes);
        w_raw <= bytes;
    endmethod

    method Action cfg(c);
        w_cfg <= c;
    endmethod

    method Action armed(a);
        w_armed <= a;
    endmethod

    method Action capture_raw;
        pw_capture.send;
    endmethod

    method overflow = pw_ovf;
    method hunting  = !rg_aligned;
    method timeout  = rg_snap;
    interface out   = f_out;
endmodule

endpackage
