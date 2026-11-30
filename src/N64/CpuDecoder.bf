// Ported from ares (ISC license), ares/n64/cpu/{interpreter.cpp (decoder tables), decoder.cpp is JIT-only and not ported}
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// The emux instructions (COP0 funct 0x20, 0x25, 0x27, 0x28, 0x29, 0x2a, 0x2c: XDETECT, XLOG, ...) are ares-specific
// homebrew helpers and are not ported (they decode as no-ops).
using System;

namespace BeefEmu.N64;

extension Cpu
{
	[DisableChecks] void DecoderEXECUTE(uint32 op)
	{
		int rs = (int)((op >> 21) & 31);
		int rt = (int)((op >> 16) & 31);
		int16 imm = (int16)op;
		uint16 uimm = (uint16)op;

		switch (op >> 26)
		{
		case 0x00: DecoderSPECIAL(op);
		case 0x01: DecoderREGIMM(op);
		case 0x02: J(op & 0x03ff'ffff);
		case 0x03: JAL(op & 0x03ff'ffff);
		case 0x04: BEQ(rs, rt, imm);
		case 0x05: BNE(rs, rt, imm);
		case 0x06: BLEZ(rs, imm);
		case 0x07: BGTZ(rs, imm);
		case 0x08: ADDI(rt, rs, imm);
		case 0x09: ADDIU(rt, rs, imm);
		case 0x0a: SLTI(rt, rs, imm);
		case 0x0b: SLTIU(rt, rs, imm);
		case 0x0c: ANDI(rt, rs, uimm);
		case 0x0d: ORI(rt, rs, uimm);
		case 0x0e: XORI(rt, rs, uimm);
		case 0x0f: LUI(rt, uimm);
		case 0x10: DecoderSCC(op);
		case 0x11: DecoderFPU(op);
		case 0x12: DecoderCOP2(op);
		case 0x13: ExcReservedInstruction(); // COP3
		case 0x14: BEQL(rs, rt, imm);
		case 0x15: BNEL(rs, rt, imm);
		case 0x16: BLEZL(rs, imm);
		case 0x17: BGTZL(rs, imm);
		case 0x18: DADDI(rt, rs, imm);
		case 0x19: DADDIU(rt, rs, imm);
		case 0x1a: LDL(rt, rs, imm);
		case 0x1b: LDR(rt, rs, imm);
		case 0x1c, 0x1d, 0x1e, 0x1f: ExcReservedInstruction(); // INVALID
		case 0x20: LB(rt, rs, imm);
		case 0x21: LH(rt, rs, imm);
		case 0x22: LWL(rt, rs, imm);
		case 0x23: LW(rt, rs, imm);
		case 0x24: LBU(rt, rs, imm);
		case 0x25: LHU(rt, rs, imm);
		case 0x26: LWR(rt, rs, imm);
		case 0x27: LWU(rt, rs, imm);
		case 0x28: SB(rt, rs, imm);
		case 0x29: SH(rt, rs, imm);
		case 0x2a: SWL(rt, rs, imm);
		case 0x2b: SW(rt, rs, imm);
		case 0x2c: SDL(rt, rs, imm);
		case 0x2d: SDR(rt, rs, imm);
		case 0x2e: SWR(rt, rs, imm);
		case 0x2f: CACHE(rt, rs, imm);
		case 0x30: LL(rt, rs, imm);
		case 0x31: LWC1(rt, rs, imm);
		case 0x32: DecoderCOP2(op); // LWC2
		case 0x33: ExcReservedInstruction(); // LWC3
		case 0x34: LLD(rt, rs, imm);
		case 0x35: LDC1(rt, rs, imm);
		case 0x36: DecoderCOP2(op); // LDC2
		case 0x37: LD(rt, rs, imm);
		case 0x38: SC(rt, rs, imm);
		case 0x39: SWC1(rt, rs, imm);
		case 0x3a: DecoderCOP2(op); // SWC2
		case 0x3b: ExcReservedInstruction(); // SWC3
		case 0x3c: SCD(rt, rs, imm);
		case 0x3d: SDC1(rt, rs, imm);
		case 0x3e: DecoderCOP2(op); // SDC2
		case 0x3f: SD(rt, rs, imm);
		}
	}

	[DisableChecks] void DecoderSPECIAL(uint32 op)
	{
		int rs = (int)((op >> 21) & 31);
		int rt = (int)((op >> 16) & 31);
		int rd = (int)((op >> 11) & 31);
		int sa = (int)((op >> 6) & 31);

		switch (op & 0x3f)
		{
		case 0x00: SLL(rd, rt, sa);
		case 0x02: SRL(rd, rt, sa);
		case 0x03: SRA(rd, rt, sa);
		case 0x04: SLLV(rd, rt, rs);
		case 0x06: SRLV(rd, rt, rs);
		case 0x07: SRAV(rd, rt, rs);
		case 0x08: JR(rs);
		case 0x09: JALR(rd, rs);
		case 0x0c: SYSCALL();
		case 0x0d: BREAK();
		case 0x0f: SYNC();
		case 0x10: MFHI(rd);
		case 0x11: MTHI(rs);
		case 0x12: MFLO(rd);
		case 0x13: MTLO(rs);
		case 0x14: DSLLV(rd, rt, rs);
		case 0x16: DSRLV(rd, rt, rs);
		case 0x17: DSRAV(rd, rt, rs);
		case 0x18: MULT(rs, rt);
		case 0x19: MULTU(rs, rt);
		case 0x1a: DIV(rs, rt);
		case 0x1b: DIVU(rs, rt);
		case 0x1c: DMULT(rs, rt);
		case 0x1d: DMULTU(rs, rt);
		case 0x1e: DDIV(rs, rt);
		case 0x1f: DDIVU(rs, rt);
		case 0x20: ADD(rd, rs, rt);
		case 0x21: ADDU(rd, rs, rt);
		case 0x22: SUB(rd, rs, rt);
		case 0x23: SUBU(rd, rs, rt);
		case 0x24: AND(rd, rs, rt);
		case 0x25: OR(rd, rs, rt);
		case 0x26: XOR(rd, rs, rt);
		case 0x27: NOR(rd, rs, rt);
		case 0x2a: SLT(rd, rs, rt);
		case 0x2b: SLTU(rd, rs, rt);
		case 0x2c: DADD(rd, rs, rt);
		case 0x2d: DADDU(rd, rs, rt);
		case 0x2e: DSUB(rd, rs, rt);
		case 0x2f: DSUBU(rd, rs, rt);
		case 0x30: TGE(rs, rt);
		case 0x31: TGEU(rs, rt);
		case 0x32: TLT(rs, rt);
		case 0x33: TLTU(rs, rt);
		case 0x34: TEQ(rs, rt);
		case 0x36: TNE(rs, rt);
		case 0x38: DSLL(rd, rt, sa);
		case 0x3a: DSRL(rd, rt, sa);
		case 0x3b: DSRA(rd, rt, sa);
		case 0x3c: DSLL(rd, rt, sa + 32);
		case 0x3e: DSRL(rd, rt, sa + 32);
		case 0x3f: DSRA(rd, rt, sa + 32);
		default: ExcReservedInstruction(); // INVALID (0x01 0x05 0x0a 0x0b 0x0e 0x15 0x28 0x29 0x35 0x37 0x39 0x3d)
		}
	}

	void DecoderREGIMM(uint32 op)
	{
		int rs = (int)((op >> 21) & 31);
		int16 imm = (int16)op;

		switch ((op >> 16) & 0x1f)
		{
		case 0x00: BLTZ(rs, imm);
		case 0x01: BGEZ(rs, imm);
		case 0x02: BLTZL(rs, imm);
		case 0x03: BGEZL(rs, imm);
		case 0x08: TGEI(rs, imm);
		case 0x09: TGEIU(rs, imm);
		case 0x0a: TLTI(rs, imm);
		case 0x0b: TLTIU(rs, imm);
		case 0x0c: TEQI(rs, imm);
		case 0x0e: TNEI(rs, imm);
		case 0x10: BLTZAL(rs, imm);
		case 0x11: BGEZAL(rs, imm);
		case 0x12: BLTZALL(rs, imm);
		case 0x13: BGEZALL(rs, imm);
		default: ExcReservedInstruction(); // INVALID
		}
	}

	void DecoderSCC(uint32 op)
	{
		int rt = (int)((op >> 16) & 31);
		int rd = (int)((op >> 11) & 31);

		switch ((op >> 21) & 0x1f)
		{
		case 0x00: MFC0(rt, rd); return;
		case 0x01: DMFC0(rt, rd); return;
		case 0x02: return; // CFC0
		case 0x03: ExcReservedInstruction(); return;
		case 0x04: MTC0(rt, rd); return;
		case 0x05: DMTC0(rt, rd); return;
		case 0x06: return; // CTC0
		case 0x07: ExcReservedInstruction(); return;
		case 0x08: return; // BC0
		case 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f: ExcReservedInstruction(); return;
		}

		switch (op & 0x3f)
		{
		case 0x01: TLBR();
		case 0x02: TLBWI();
		case 0x06: TLBWR();
		case 0x08: TLBP();
		case 0x10: ExcReservedInstruction(); // RFE
		case 0x18: ERET();
		}
	}

	void DecoderFPU(uint32 op)
	{
		int rt = (int)((op >> 16) & 31);
		int rd = (int)((op >> 11) & 31);
		int fs = rd;
		int ft = rt;
		int fd = (int)((op >> 6) & 31);
		int fmt = (int)((op >> 21) & 0x1f);
		int f = (int)(op & 0x3f);

		switch (fmt)
		{
		case 0x00: MFC1(rt, fs); return;
		case 0x01: DMFC1(rt, fs); return;
		case 0x02: CFC1(rt, rd); return;
		case 0x03: COP1UNIMPLEMENTED(); return; // DCFC1
		case 0x04: MTC1(rt, fs); return;
		case 0x05: DMTC1(rt, fs); return;
		case 0x06: CTC1(rt, rd); return;
		case 0x07: COP1UNIMPLEMENTED(); return; // DCTC1
		case 0x08:
			if (rt >= 4) { COP1UNIMPLEMENTED(); return; }
			BC1((rt & 1) != 0, ((op >> 17) & 1) != 0, (int16)op);
			return;
		case 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f:
			COP1UNIMPLEMENTED();
			return;
		}

		if (fmt == 16 || fmt == 17) // S, D
		{
			bool dbl = fmt == 17;
			switch (f)
			{
			case 0x00, 0x01, 0x02, 0x03: FpuArith(fd, fs, ft, dbl, f); return;
			case 0x04: if (dbl) FSQRT_D(fd, fs); else FSQRT_S(fd, fs); return;
			case 0x05: if (dbl) FABS_D(fd, fs); else FABS_S(fd, fs); return;
			case 0x06: FMOV_D(fd, fs); return; // FMOV_S is FMOV_D
			case 0x07: if (dbl) FNEG_D(fd, fs); else FNEG_S(fd, fs); return;
			case 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f:
				// ROUND/TRUNC/CEIL/FLOOR .L (08..0b) and .W (0c..0f)
				FpuToInt(fd, fs, dbl, f < 12, f & 3);
				return;
			case 0x20:
				if (dbl) FCVT_S_D(fd, fs);
				else COP1UNIMPLEMENTED(); // FCVT_S_S
				return;
			case 0x21:
				if (dbl) COP1UNIMPLEMENTED(); // FCVT_D_D
				else FCVT_D_S(fd, fs);
				return;
			case 0x24: FpuToInt(fd, fs, dbl, false, 4); return; // FCVT_W_S/D
			case 0x25: FpuToInt(fd, fs, dbl, true, 4); return;  // FCVT_L_S/D
			case 0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
				 0x38, 0x39, 0x3a, 0x3b, 0x3c, 0x3d, 0x3e, 0x3f:
				FpuCompare(fs, ft, dbl, f & 15);
				return;
			}
		}
		else if (fmt == 20) // W
		{
			switch (f)
			{
			case 0x20: FCVT_S_W(fd, fs); return;
			case 0x21: FCVT_D_W(fd, fs); return;
			}
		}
		else if (fmt == 21) // L
		{
			switch (f)
			{
			case 0x20: FCVT_S_L(fd, fs); return;
			case 0x21: FCVT_D_L(fd, fs); return;
			}
		}

		COP1UNIMPLEMENTED();
	}

	void DecoderCOP2(uint32 op)
	{
		int rt = (int)((op >> 16) & 31);
		int rd = (int)((op >> 11) & 31);

		switch ((op >> 21) & 0x1f)
		{
		case 0x00: MFC2(rt, rd); return;
		case 0x01: DMFC2(rt, rd); return;
		case 0x02: CFC2(rt, rd); return;
		case 0x04: MTC2(rt, rd); return;
		case 0x05: DMTC2(rt, rd); return;
		case 0x06: CTC2(rt, rd); return;
		}
		COP2INVALID();
	}
}
