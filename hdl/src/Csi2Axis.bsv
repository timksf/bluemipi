package Csi2Axis;

import FIFOF :: *;
import GetPut :: *;
import Vector :: *;
import AXI4_Stream :: *;

import Csi2Rx :: *;

/*
 * CSI-2 events to an AXI4-Stream video stream (UG934 conventions): one beat per payload word of n bytes,
 * tdata[7:0] the first byte, tkeep the valid bytes, tlast on the last beat of every long packet (end of
 * line), tuser[0] on the first beat after a frame start. tid carries the data type and tdest the virtual
 * channel, so a consumer can separate embedded data from video. Long packets with a CRC error still leave,
 * crc_error pulses when their CRC result arrives. Backpressure stalls the input FIFO.
 */
(* always_ready *)
interface Csi2AxisOut_ifc#(numeric type n);
    interface AXI4_Stream_Wr_Fab#(TMul#(n, 8), 1) axis;
    method Bool frame_start;        //pulse per frame start packet
    method Bool line_end;           //pulse per last beat
    method Bool crc_error;          //pulse per long packet with a CRC mismatch
endinterface

module mkCsi2AxisOut#(FIFOF#(Csi2Out_t#(n)) f_in)(Csi2AxisOut_ifc#(n))
    provisos(
        Mul#(n, 8, dw),
        Div#(dw, 8, n)
    );
    AXI4_Stream_Wr#(dw, 1) i_tx     <- mkAXI4_Stream_Wr(2);
    Reg#(Bool)             rg_sof   <- mkReg(False);
    Reg#(Bit#(6))          rg_dt    <- mkReg(0);
    Reg#(Bit#(2))          rg_vc    <- mkReg(0);
    PulseWire              pw_fs    <- mkPulseWire;
    PulseWire              pw_eol   <- mkPulseWire;
    PulseWire              pw_crc   <- mkPulseWire;

    function Bit#(n) keep_mask(Csi2Count_t#(n) count);
        Bit#(n) k = 0;
        for(Integer i = 0; i < valueOf(n); i = i + 1)
            if(fromInteger(i) < count) k[i] = 1;
        return k;
    endfunction

    rule r_payload (f_in.first matches tagged Payload .p);
        f_in.deq;
        i_tx.pkg.put(AXI4_Stream_Pkg {
            data: pack(p.data),
            user: pack(rg_sof),
            keep: keep_mask(p.count),
            dest: zeroExtend(rg_vc),
            id:   zeroExtend(rg_dt),
            last: p.last
        });
        rg_sof <= False;
        if(p.last) pw_eol.send;
    endrule

    rule r_other (!(f_in.first matches tagged Payload .p ? True : False));
        let x = f_in.first;
        f_in.deq;
        case(x) matches
            tagged Header .h: begin
                if(h.dt == 'h00) begin
                    rg_sof <= True;
                    pw_fs.send;
                end else if(h.dt >= 'h10) begin
                    rg_dt <= h.dt;
                    rg_vc <= h.vc;
                end
            end
            tagged LongEnd .ok: if(!ok) pw_crc.send;
            default: noAction;
        endcase
    endrule

    interface axis        = i_tx.fab;
    method frame_start    = pw_fs;
    method line_end       = pw_eol;
    method crc_error      = pw_crc;
endmodule

endpackage
