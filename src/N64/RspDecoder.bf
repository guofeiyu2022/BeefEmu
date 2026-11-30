// Ported from ares (ISC license), ares/n64/rsp/decoder.cpp: RSP instruction decoder producing OpInfo (register use/def masks,
// load/store/branch/vector flags) for the dual-issue pipeline model. UsesDmem / MayHalt / EndBlock flags are only used by the
// recompiler and are not kept.
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.N64;

extension Rsp
{
	[Inline] static void RUse(ref OpInfo i, uint32 n) { i.rUse |= 1U << n; }
	[Inline] static void RDef(ref OpInfo i, uint32 n) { i.rDef |= 1U << n; }
	[Inline] static void RDefB(ref OpInfo i, uint32 n) { i.rDef |= 1U << n; i.flags |= OpBypass; }
	[Inline] static void VUse(ref OpInfo i, uint32 n) { i.vUse |= 1U << n; }
	[Inline] static void VDef(ref OpInfo i, uint32 n) { i.vDef |= 1U << n; }
	[Inline] static void VGUse(ref OpInfo i, uint32 n) { i.vUse |= 0xffU << (int)(n & ~7U); }
	[Inline] static void VGDef(ref OpInfo i, uint32 n) { i.vDef |= 0xffU << (int)(n & ~7U); }
	[Inline] static void VCUse(ref OpInfo i, uint32 n) { i.vcUse |= 1U << (int)(n & 3); }
	[Inline] static void VCDef(ref OpInfo i, uint32 n) { i.vcDef |= 1U << (int)(n & 3); }
	[Inline] static void VCRef(ref OpInfo i, uint32 n) { VCUse(ref i, n); VCDef(ref i, n); }
	[Inline] static void VFRef(ref OpInfo i, uint32 n) { i.vfake |= 1U << n; }

	const uint32 VCO = 0;
	const uint32 VCC = 1;
	const uint32 VCE_ = 2;

	// RSP::decoderEXECUTE
	public static OpInfo DecodeExecute(uint32 ins)
	{
		OpInfo i = default;
		uint32 rd = ins >> 11 & 31;
		uint32 rt = ins >> 16 & 31;
		uint32 rs = ins >> 21 & 31;

		switch (ins >> 26)
		{
		case 0x00: return DecodeSpecial(ins);
		case 0x01: return DecodeRegimm(ins);
		case 0x02: i.flags |= OpBranch; // J
		case 0x03: RDefB(ref i, 31); i.flags |= OpBranch; // JAL
		case 0x04, 0x05: RUse(ref i, rs); RUse(ref i, rt); i.flags |= OpBranch; // BEQ BNE
		case 0x06, 0x07: RUse(ref i, rs); i.flags |= OpBranch; // BLEZ BGTZ
		case 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e: // ADDI ADDIU SLTI SLTIU ANDI ORI XORI
			RDefB(ref i, rt); RUse(ref i, rs);
		case 0x0f: RDefB(ref i, rt); // LUI
		case 0x10: return DecodeScc(ins);
		case 0x12: return DecodeVu(ins);
		case 0x20, 0x21, 0x23, 0x24, 0x25, 0x27: // LB LH LW LBU LHU LWU
			RDef(ref i, rt); RUse(ref i, rs); i.flags |= OpLoad;
		case 0x28, 0x29, 0x2b: // SB SH SW
			RUse(ref i, rt); RUse(ref i, rs); i.flags |= OpStore;
		case 0x32: return DecodeLwc2(ins);
		case 0x3a: return DecodeSwc2(ins);
		default: // INVALID
		}
		return i;
	}

	// RSP::decoderSPECIAL
	static OpInfo DecodeSpecial(uint32 ins)
	{
		OpInfo i = default;
		uint32 rd = ins >> 11 & 31;
		uint32 rt = ins >> 16 & 31;
		uint32 rs = ins >> 21 & 31;

		switch (ins & 0x3f)
		{
		case 0x00, 0x02, 0x03: RDefB(ref i, rd); RUse(ref i, rt); // SLL SRL SRA
		case 0x04, 0x06, 0x07: RDefB(ref i, rd); RUse(ref i, rt); RUse(ref i, rs); // SLLV SRLV SRAV
		case 0x08: RUse(ref i, rs); i.flags |= OpBranch; // JR
		case 0x09: RDefB(ref i, rd); RUse(ref i, rs); i.flags |= OpBranch; // JALR
		case 0x0d: i.flags |= OpBranch; // BREAK
		case 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2a, 0x2b: // ADD ADDU SUB SUBU AND OR XOR NOR SLT SLTU
			RDefB(ref i, rd); RUse(ref i, rs); RUse(ref i, rt);
		default: // INVALID
		}
		return i;
	}

	// RSP::decoderREGIMM
	static OpInfo DecodeRegimm(uint32 ins)
	{
		OpInfo i = default;
		uint32 rs = ins >> 21 & 31;

		switch (ins >> 16 & 0x1f)
		{
		case 0x00, 0x01: RUse(ref i, rs); i.flags |= OpBranch; // BLTZ BGEZ
		case 0x10, 0x11: RDefB(ref i, 31); RUse(ref i, rs); i.flags |= OpBranch; // BLTZAL BGEZAL
		default:
		}
		return i;
	}

	// RSP::decoderSCC
	static OpInfo DecodeScc(uint32 ins)
	{
		OpInfo i = default;
		uint32 rd = ins >> 11 & 31;
		uint32 rt = ins >> 16 & 31;
		uint32 xrt = ins >> 15 & 31;
		uint32 xrd = ins >> 20 & 31;
		uint32 sub = ins >> 21 & 0x1f;

		if (sub < 0x10)
		{
			switch (sub)
			{
			case 0x00: RDef(ref i, rt); i.flags |= OpLoad | OpStore; // MFC0
			case 0x04: RUse(ref i, rt); i.flags |= OpLoad | OpStore; // MTC0
			default:
			}
			return i;
		}

		switch (ins & 0x3f)
		{
		case 0x20: RDefB(ref i, xrd); // XDETECT
		case 0x25: RUse(ref i, xrd); RUse(ref i, xrt); // XLOG
		case 0x26: RUse(ref i, xrd); // XLOGREGS
		case 0x27: RUse(ref i, xrd); RUse(ref i, xrt); // XHEXDUMP
		case 0x28: RUse(ref i, xrd); // XPROF
		case 0x29: RUse(ref i, xrd); RUse(ref i, xrt); RDefB(ref i, xrt); // XPROFREAD
		case 0x2a: RUse(ref i, xrt); // XEXCEPTION
		default:
		}
		return i;
	}

	// RSP::decoderVU
	static OpInfo DecodeVu(uint32 ins)
	{
		OpInfo i = default;
		uint32 rd = ins >> 11 & 31;
		uint32 rt = ins >> 16 & 31;
		uint32 vd = ins >> 6 & 31;
		uint32 vs = ins >> 11 & 31;
		uint32 vt = ins >> 16 & 31;
		uint32 sub = ins >> 21 & 0x1f;

		if (sub < 0x10)
		{
			switch (sub)
			{
			case 0x00: RDef(ref i, rt); VUse(ref i, vs); i.flags |= OpLoad | OpStore; // MFC2
			case 0x02: RDef(ref i, rt); VCUse(ref i, rd); i.flags |= OpLoad | OpStore; // CFC2
			case 0x04: RUse(ref i, rt); VDef(ref i, vs); i.flags |= OpLoad | OpStore | OpVNopGroup; // MTC2
			case 0x06: RUse(ref i, rt); VCDef(ref i, rd); i.flags |= OpLoad | OpStore; // CTC2
			default:
			}
			return i;
		}

		switch (ins & 0x3f)
		{
		case 0x00, 0x01, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0c, 0x0d, 0x0e, 0x0f: // VMULF VMULU VMULQ VMUDL.. VMACF VMACU VMADL..
			VDef(ref i, vd); VUse(ref i, vs); VUse(ref i, vt); i.flags |= OpVector;
		case 0x02, 0x0a: // VRNDP VRNDN
			VDef(ref i, vd); VUse(ref i, vt); i.flags |= OpVector;
		case 0x0b: // VMACQ
			VDef(ref i, vd); i.flags |= OpVector;
		case 0x10, 0x11, 0x13, 0x14, 0x15: // VADD VSUB VABS VADDC VSUBC
			VDef(ref i, vd); VUse(ref i, vs); VUse(ref i, vt); VCRef(ref i, VCO); i.flags |= OpVector;
		case 0x1d: // VSAR
			VDef(ref i, vd); i.flags |= OpVector;
		case 0x20, 0x21, 0x22, 0x23, 0x27: // VLT VEQ VNE VGE VMRG
			VDef(ref i, vd); VUse(ref i, vs); VUse(ref i, vt); VCRef(ref i, VCO); VCRef(ref i, VCC); i.flags |= OpVector;
		case 0x24, 0x25, 0x26: // VCL VCH VCR
			VDef(ref i, vd); VUse(ref i, vs); VUse(ref i, vt); VCRef(ref i, VCO); VCRef(ref i, VCC); VCRef(ref i, VCE_); i.flags |= OpVector;
		case 0x28, 0x29, 0x2a, 0x2b, 0x2c, 0x2d: // VAND VNAND VOR VNOR VXOR VNXOR
			VDef(ref i, vd); VUse(ref i, vs); VUse(ref i, vt); i.flags |= OpVector;
		case 0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36: // VRCP VRCPL VRCPH VMOV VRSQ VRSQL VRSQH
			VDef(ref i, vd); VFRef(ref i, vs); VUse(ref i, vt); i.flags |= OpVector;
		case 0x37: // VNOP
			VFRef(ref i, vd); i.flags |= OpVector | OpVNopGroup;
		default: // VZERO variants and VNULL (0x3f)
			i.flags |= OpVector;
		}
		return i;
	}

	// RSP::decoderLWC2
	static OpInfo DecodeLwc2(uint32 ins)
	{
		OpInfo i = default;
		uint32 rs = ins >> 21 & 31;
		uint32 vt = ins >> 16 & 31;

		switch (ins >> 11 & 0x1f)
		{
		case 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09: // LBV LSV LLV LDV LQV LRV LPV LUV LHV LFV
			VDef(ref i, vt); RUse(ref i, rs); i.flags |= OpLoad;
		case 0x0b: // LTV
			VGDef(ref i, vt); RUse(ref i, rs); i.flags |= OpLoad | OpVNopGroup;
		default:
		}
		return i;
	}

	// RSP::decoderSWC2
	static OpInfo DecodeSwc2(uint32 ins)
	{
		OpInfo i = default;
		uint32 rs = ins >> 21 & 31;
		uint32 vt = ins >> 16 & 31;

		switch (ins >> 11 & 0x1f)
		{
		case 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a: // SBV SSV SLV SDV SQV SRV SPV SUV SHV SFV SWV
			VUse(ref i, vt); RUse(ref i, rs); i.flags |= OpStore;
		case 0x0b: // STV
			VGUse(ref i, vt); RUse(ref i, rs); i.flags |= OpStore;
		default:
		}
		return i;
	}
}
