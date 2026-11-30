// Ported from ares (ISC license), ares/n64/cpu/{interpreter-ipu.cpp,algorithms.cpp (integer part)}
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// Register operands are passed as indices into ipu.r (ares passes r64& references). rs/rt/rd are read at the same point
// of the instruction as in ares, which matters for e.g. BLTZAL with rs = RA.
using System;

namespace BeefEmu.N64;

extension Cpu
{
	[Inline] static uint64 SExt32(uint32 v) => (uint64)(int64)(int32)v;
	[Inline] static uint64 SImm(int16 imm) => (uint64)(int64)imm;
	[Inline] static uint64 BranchOffset(int16 imm) => (uint64)(int64)((int32)imm << 2);

	// 128-bit helpers (Beef has no int128): unsigned 64x64 -> 128, returns low half, hi = high half
	static uint64 MulU64(uint64 a, uint64 b, out uint64 hi)
	{
		uint64 a0 = a & 0xffff'ffff, a1 = a >> 32;
		uint64 b0 = b & 0xffff'ffff, b1 = b >> 32;
		uint64 p00 = a0 * b0;
		uint64 p01 = a0 * b1;
		uint64 p10 = a1 * b0;
		uint64 p11 = a1 * b1;
		uint64 mid = (p00 >> 32) + (p01 & 0xffff'ffff) + (p10 & 0xffff'ffff);
		hi = p11 + (p01 >> 32) + (p10 >> 32) + (mid >> 32);
		return (mid << 32) | (p00 & 0xffff'ffff);
	}

	// signed 64x64 -> 128 (two's complement correction of the unsigned product)
	static uint64 MulS64(int64 a, int64 b, out uint64 hi)
	{
		uint64 lo = MulU64((uint64)a, (uint64)b, out hi);
		if (a < 0) hi -= (uint64)b;
		if (b < 0) hi -= (uint64)a;
		return lo;
	}

	// ---------------------------------------------------------------------------------------------------------------

	void ADD(int rd, int rs, int rt)
	{
		uint32 a = (uint32)ipu.r[rs], b = (uint32)ipu.r[rt];
		if ((~(a ^ b) & (a ^ (a + b)) & 0x8000'0000U) != 0) { ExcArithmeticOverflow(); return; }
		ipu.r[rd] = SExt32(a + b);
	}

	void ADDI(int rt, int rs, int16 imm)
	{
		uint32 a = (uint32)ipu.r[rs], i = (uint32)(int32)imm;
		if ((~(a ^ i) & (a ^ (a + i)) & 0x8000'0000U) != 0) { ExcArithmeticOverflow(); return; }
		ipu.r[rt] = SExt32(a + i);
	}

	[Inline] void ADDIU(int rt, int rs, int16 imm)
	{
		ipu.r[rt] = SExt32((uint32)ipu.r[rs] + (uint32)(int32)imm);
	}

	[Inline] void ADDU(int rd, int rs, int rt)
	{
		ipu.r[rd] = SExt32((uint32)ipu.r[rs] + (uint32)ipu.r[rt]);
	}

	[Inline] void AND(int rd, int rs, int rt) { ipu.r[rd] = ipu.r[rs] & ipu.r[rt]; }
	[Inline] void ANDI(int rt, int rs, uint16 imm) { ipu.r[rt] = ipu.r[rs] & imm; }

	void BEQ(int rs, int rt, int16 imm)
	{
		if (ipu.r[rs] == ipu.r[rt]) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeNoBranch();
	}

	void BEQL(int rs, int rt, int16 imm)
	{
		if (ipu.r[rs] == ipu.r[rt]) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeSkip();
	}

	void BGEZ(int rs, int16 imm)
	{
		if ((int64)ipu.r[rs] >= 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeNoBranch();
	}

	void BGEZAL(int rs, int16 imm)
	{
		if ((int64)ipu.r[rs] >= 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeNoBranch();
		ipu.r[31] = SExt32((uint32)(mPipePc + 4));
	}

	void BGEZALL(int rs, int16 imm)
	{
		ipu.r[31] = SExt32((uint32)(mPipePc + 4));
		if ((int64)ipu.r[rs] >= 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeSkip();
	}

	void BGEZL(int rs, int16 imm)
	{
		if ((int64)ipu.r[rs] >= 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeSkip();
	}

	void BGTZ(int rs, int16 imm)
	{
		if ((int64)ipu.r[rs] > 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeNoBranch();
	}

	void BGTZL(int rs, int16 imm)
	{
		if ((int64)ipu.r[rs] > 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeSkip();
	}

	void BLEZ(int rs, int16 imm)
	{
		if ((int64)ipu.r[rs] <= 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeNoBranch();
	}

	void BLEZL(int rs, int16 imm)
	{
		if ((int64)ipu.r[rs] <= 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeSkip();
	}

	void BLTZ(int rs, int16 imm)
	{
		if ((int64)ipu.r[rs] < 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeNoBranch();
	}

	void BLTZAL(int rs, int16 imm)
	{
		ipu.r[31] = SExt32((uint32)(mPipePc + 4));
		if ((int64)ipu.r[rs] < 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeNoBranch();
	}

	void BLTZALL(int rs, int16 imm)
	{
		ipu.r[31] = SExt32((uint32)(mPipePc + 4));
		if ((int64)ipu.r[rs] < 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeSkip();
	}

	void BLTZL(int rs, int16 imm)
	{
		if ((int64)ipu.r[rs] < 0) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeSkip();
	}

	void BNE(int rs, int rt, int16 imm)
	{
		if (ipu.r[rs] != ipu.r[rt]) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeNoBranch();
	}

	void BNEL(int rs, int rt, int16 imm)
	{
		if (ipu.r[rs] != ipu.r[rt]) PipeBranch(mPipePc + BranchOffset(imm));
		else PipeSkip();
	}

	void BREAK()
	{
		ExcBreakpoint();
	}

	void CACHE(int operation, int rs, int16 imm)
	{
		PhysAccess access = Devirtualize(ipu.r[rs] + SImm(imm), 4, false);
		if (!access.found) return;

		switch (operation)
		{
		case 0x00: // icache index invalidate
		{
			int line = IcacheLine(access.vaddr);
			mIcTag[line] = access.paddr & ~0xfffU;
			mIcTag[line] &= ~1U;
		}
		case 0x04: // icache load tag
		{
			int line = IcacheLine(access.vaddr);
			scc.tagLo = 0;
			SetTagLoPrimaryCacheState((mIcTag[line] & 1) != 0 ? 2U : 0U);
			SetTagLoPhysicalAddress(mIcTag[line]);
		}
		case 0x08: // icache store tag
		{
			int line = IcacheLine(access.vaddr);
			mIcTag[line] = TagLoPhysicalAddress;
			if ((TagLoPrimaryCacheState & 2) != 0) mIcTag[line] |= 1;
			else mIcTag[line] &= ~1U;
		}
		case 0x10: // icache hit invalidate
		{
			int line = IcacheLine(access.vaddr);
			if (IcacheHit(line, access.paddr)) mIcTag[line] &= ~1U;
		}
		case 0x14: // icache fill
		{
			int line = IcacheLine(access.vaddr);
			IcacheFill(line, access.paddr);
		}
		case 0x18: // icache hit write back
		{
			int line = IcacheLine(access.vaddr);
			if (IcacheHit(line, access.paddr)) IcacheWriteBack(line);
		}
		case 0x01: // dcache index write back invalidate
		{
			int line = DcacheLine(access.vaddr);
			bool valid = (mDcTag[line] & 1) != 0;
			if (valid && mDcDirty[line] != 0) DcacheWriteBack(line);
			if (valid) mDcTag[line] = access.paddr & ~0xfffU;
			mDcTag[line] &= ~1U;
		}
		case 0x05: // dcache index load tag
		{
			int line = DcacheLine(access.vaddr);
			scc.tagLo = 0;
			SetTagLoPrimaryCacheState((mDcTag[line] & 1) != 0 ? 3U : 0U);
			SetTagLoPhysicalAddress(mDcTag[line]);
		}
		case 0x09: // dcache index store tag
		{
			int line = DcacheLine(access.vaddr);
			mDcTag[line] = TagLoPhysicalAddress;
			if ((TagLoPrimaryCacheState & 2) != 0) mDcTag[line] |= 1;
			else mDcTag[line] &= ~1U;
		}
		case 0x0d: // dcache create dirty exclusive
		{
			int line = DcacheLine(access.vaddr);
			if (!DcacheHit(line, access.paddr))
			{
				if ((mDcTag[line] & 1) != 0 && mDcDirty[line] != 0) DcacheWriteBack(line);
				mDcDirty[line] = 0;
			}
			mDcTag[line] = access.paddr & ~0xfffU;
			mDcTag[line] |= 1;
		}
		case 0x11: // dcache hit invalidate
		{
			int line = DcacheLine(access.vaddr);
			if (DcacheHit(line, access.paddr)) mDcTag[line] &= ~1U;
		}
		case 0x15: // dcache hit write back invalidate
		{
			int line = DcacheLine(access.vaddr);
			if (DcacheHit(line, access.paddr))
			{
				if (mDcDirty[line] != 0) DcacheWriteBack(line);
				mDcTag[line] &= ~1U;
			}
		}
		case 0x19: // dcache hit write back
		{
			int line = DcacheLine(access.vaddr);
			if (DcacheHit(line, access.paddr))
			{
				if (mDcDirty[line] != 0)
				{
					DcacheWriteBack(line);
					mDcDirty[line] = 0;
				}
			}
		}
		}
	}

	// ares SCC::TagLo helpers
	uint32 TagLoPrimaryCacheState => (scc.tagLo >> 6) & 3;
	uint32 TagLoPhysicalAddress => ((scc.tagLo >> 8) & 0xf'ffff) << 12;
	void SetTagLoPrimaryCacheState(uint32 state) { scc.tagLo = (scc.tagLo & ~(3U << 6)) | ((state & 3) << 6); }
	void SetTagLoPhysicalAddress(uint32 address) { scc.tagLo = (scc.tagLo & ~(0xf'ffffU << 8)) | (((address >> 12) & 0xf'ffff) << 8); }

	[Inline] bool Reserved64() => !KernelMode && context.bits == 32;

	void DADD(int rd, int rs, int rt)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 a = ipu.r[rs], b = ipu.r[rt];
		if ((~(a ^ b) & (a ^ (a + b)) & (1UL << 63)) != 0) { ExcArithmeticOverflow(); return; }
		ipu.r[rd] = a + b;
	}

	void DADDI(int rt, int rs, int16 imm)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 a = ipu.r[rs], i = SImm(imm);
		if ((~(a ^ i) & (a ^ (a + i)) & (1UL << 63)) != 0) { ExcArithmeticOverflow(); return; }
		ipu.r[rt] = a + i;
	}

	void DADDIU(int rt, int rs, int16 imm)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		ipu.r[rt] = ipu.r[rs] + SImm(imm);
	}

	void DADDU(int rd, int rs, int rt)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		ipu.r[rd] = ipu.r[rs] + ipu.r[rt];
	}

	void DDIV(int rs, int rt)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		int64 a = (int64)ipu.r[rs], b = (int64)ipu.r[rt];
		if (b != 0)
		{
			if (a != int64.MinValue || b != -1)
			{
				ipu.lo = (uint64)(a / b);
				ipu.hi = (uint64)(a % b);
			}
			else
			{
				ipu.lo = (uint64)a;
				ipu.hi = 0;
			}
		}
		else
		{
			ipu.lo = a < 0 ? 1UL : uint64.MaxValue;
			ipu.hi = (uint64)a;
		}
		Step((69 - 1) * 2);
	}

	void DDIVU(int rs, int rt)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 a = ipu.r[rs], b = ipu.r[rt];
		if (b != 0)
		{
			ipu.lo = a / b;
			ipu.hi = a % b;
		}
		else
		{
			ipu.lo = uint64.MaxValue;
			ipu.hi = a;
		}
		Step((69 - 1) * 2);
	}

	void DIV(int rs, int rt)
	{
		int32 a = (int32)ipu.r[rs];
		int64 b = (int64)ipu.r[rt];
		if (b != 0)
		{
			// using s64 to match hardware behavior when input operands are not properly sign-extended
			ipu.lo = SExt32((uint32)(int32)((int64)a / b));
			ipu.hi = SExt32((uint32)(int32)((int64)a % b));
		}
		else
		{
			ipu.lo = a < 0 ? 1UL : uint64.MaxValue;
			ipu.hi = (uint64)(int64)a;
		}
		Step((37 - 1) * 2);
	}

	void DIVU(int rs, int rt)
	{
		uint32 a = (uint32)ipu.r[rs], b = (uint32)ipu.r[rt];
		if (b != 0)
		{
			ipu.lo = SExt32(a / b);
			ipu.hi = SExt32(a % b);
		}
		else
		{
			ipu.lo = uint64.MaxValue;
			ipu.hi = SExt32(a);
		}
		Step((37 - 1) * 2);
	}

	void DMULT(int rs, int rt)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 hi;
		uint64 lo = MulS64((int64)ipu.r[rs], (int64)ipu.r[rt], out hi);
		ipu.lo = lo;
		ipu.hi = hi;
		Step((8 - 1) * 2);
	}

	void DMULTU(int rs, int rt)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 hi;
		uint64 lo = MulU64(ipu.r[rs], ipu.r[rt], out hi);
		ipu.lo = lo;
		ipu.hi = hi;
		Step((8 - 1) * 2);
	}

	void DSLL(int rd, int rt, int sa)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		ipu.r[rd] = ipu.r[rt] << sa;
	}

	void DSLLV(int rd, int rt, int rs)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		ipu.r[rd] = ipu.r[rt] << ((int)(uint32)ipu.r[rs] & 63);
	}

	void DSRA(int rd, int rt, int sa)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		ipu.r[rd] = (uint64)((int64)ipu.r[rt] >> sa);
	}

	void DSRAV(int rd, int rt, int rs)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		ipu.r[rd] = (uint64)((int64)ipu.r[rt] >> ((int)(uint32)ipu.r[rs] & 63));
	}

	void DSRL(int rd, int rt, int sa)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		ipu.r[rd] = ipu.r[rt] >> sa;
	}

	void DSRLV(int rd, int rt, int rs)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		ipu.r[rd] = ipu.r[rt] >> ((int)(uint32)ipu.r[rs] & 63);
	}

	void DSUB(int rd, int rs, int rt)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 a = ipu.r[rs], b = ipu.r[rt];
		uint64 d = (uint64)(a - b);
		if (((a ^ b) & (a ^ d) & (1UL << 63)) != 0) { ExcArithmeticOverflow(); return; }
		ipu.r[rd] = d;
	}

	void DSUBU(int rd, int rs, int rt)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		ipu.r[rd] = ipu.r[rs] - ipu.r[rt];
	}

	void J(uint32 imm)
	{
		PipeBranch((mPipePc & 0xffff'ffff'f000'0000UL) | (uint64)(imm << 2));
	}

	void JAL(uint32 imm)
	{
		ipu.r[31] = mPipePc + 4;
		PipeBranch((mPipePc & 0xffff'ffff'f000'0000UL) | (uint64)(imm << 2));
	}

	void JALR(int rd, int rs)
	{
		uint64 tgt = ipu.r[rs];
		ipu.r[rd] = mPipePc + 4;
		PipeBranch(tgt);
	}

	void JR(int rs)
	{
		PipeBranch(ipu.r[rs]);
	}

	void LB(int rt, int rs, int16 imm)
	{
		uint64 data;
		if (MemRead(ipu.r[rs] + SImm(imm), 1, out data)) ipu.r[rt] = (uint64)(int64)(int8)data;
	}

	void LBU(int rt, int rs, int16 imm)
	{
		uint64 data;
		if (MemRead(ipu.r[rs] + SImm(imm), 1, out data)) ipu.r[rt] = (uint8)data;
	}

	void LD(int rt, int rs, int16 imm)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 data;
		if (MemRead(ipu.r[rs] + SImm(imm), 8, out data)) ipu.r[rt] = data;
	}

	void LDL(int rt, int rs, int16 imm)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 vaddr = ipu.r[rs] + SImm(imm);
		uint64 data = ipu.r[rt];
		uint64 mem;
		if (!MemRead(vaddr & ~7UL, 8, out mem)) return;
		int n = (int)(vaddr & 7);

		if (LittleEndian)
		{
			// case n: data = (data & (all ones >> (8 * (n + 1)... ) ) | (mem << (56 - 8n))
			int shift = 56 - 8 * n;
			uint64 keep = n == 7 ? 0 : (uint64.MaxValue >> (64 - 8 * (7 - n)));
			data = (data & keep) | (mem << shift);
		}
		else
		{
			uint64 keep = n == 0 ? 0 : ((1UL << (8 * n)) - 1);
			data = (data & keep) | (mem << (8 * n));
		}
		ipu.r[rt] = data;
	}

	void LDR(int rt, int rs, int16 imm)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 vaddr = ipu.r[rs] + SImm(imm);
		uint64 data = ipu.r[rt];
		uint64 mem;
		if (!MemRead(vaddr & ~7UL, 8, out mem)) return;
		int n = (int)(vaddr & 7);

		if (LittleEndian)
		{
			uint64 keep = n == 0 ? 0 : ~(uint64.MaxValue >> (8 * n));
			data = (data & keep) | (mem >> (8 * n));
		}
		else
		{
			uint64 keep = n == 7 ? 0 : (uint64.MaxValue << (8 * (n + 1)));
			data = (data & keep) | (mem >> (56 - 8 * n));
		}
		ipu.r[rt] = data;
	}

	void LH(int rt, int rs, int16 imm)
	{
		uint64 data;
		if (MemRead(ipu.r[rs] + SImm(imm), 2, out data)) ipu.r[rt] = (uint64)(int64)(int16)data;
	}

	void LHU(int rt, int rs, int16 imm)
	{
		uint64 data;
		if (MemRead(ipu.r[rs] + SImm(imm), 2, out data)) ipu.r[rt] = (uint16)data;
	}

	void LL(int rt, int rs, int16 imm)
	{
		PhysAccess access = Devirtualize(ipu.r[rs] + SImm(imm), 4, false);
		if (access.found)
		{
			uint64 data;
			if (MemRead(access.vaddr, 4, out data))
			{
				ipu.r[rt] = SExt32((uint32)data);
				scc.ll = access.paddr >> 4;
				scc.llbit = true;
			}
		}
	}

	void LLD(int rt, int rs, int16 imm)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		PhysAccess access = Devirtualize(ipu.r[rs] + SImm(imm), 4, false);
		if (access.found)
		{
			uint64 data;
			if (MemRead(access.vaddr, 8, out data))
			{
				ipu.r[rt] = data;
				scc.ll = access.paddr >> 4;
				scc.llbit = true;
			}
		}
	}

	[Inline] void LUI(int rt, uint16 imm)
	{
		ipu.r[rt] = SExt32((uint32)imm << 16);
	}

	void LW(int rt, int rs, int16 imm)
	{
		uint64 data;
		if (MemRead(ipu.r[rs] + SImm(imm), 4, out data)) ipu.r[rt] = SExt32((uint32)data);
	}

	void LWL(int rt, int rs, int16 imm)
	{
		uint64 vaddr = ipu.r[rs] + SImm(imm);
		uint32 data = (uint32)ipu.r[rt];
		uint64 mem;
		if (!MemRead(vaddr & ~3UL, 4, out mem)) return;
		uint32 word = (uint32)mem;
		int n = (int)(vaddr & 3);

		if (LittleEndian)
		{
			switch (n)
			{
			case 0: data = (data & 0x00ffffff) | (word << 24);
			case 1: data = (data & 0x0000ffff) | (word << 16);
			case 2: data = (data & 0x000000ff) | (word << 8);
			case 3: data = (data & 0x00000000) | (word << 0);
			}
		}
		else
		{
			switch (n)
			{
			case 0: data = (data & 0x00000000) | (word << 0);
			case 1: data = (data & 0x000000ff) | (word << 8);
			case 2: data = (data & 0x0000ffff) | (word << 16);
			case 3: data = (data & 0x00ffffff) | (word << 24);
			}
		}
		ipu.r[rt] = SExt32(data);
	}

	void LWR(int rt, int rs, int16 imm)
	{
		uint64 vaddr = ipu.r[rs] + SImm(imm);
		uint64 upper = ipu.r[rt] & 0xffff'ffff'0000'0000UL;
		uint32 data = (uint32)ipu.r[rt];
		uint64 mem;
		if (!MemRead(vaddr & ~3UL, 4, out mem)) return;
		uint32 word = (uint32)mem;
		bool signExtended = false;
		int n = (int)(vaddr & 3);

		if (LittleEndian)
		{
			switch (n)
			{
			case 0: data = (data & 0x00000000) | (word >> 0); signExtended = true;
			case 1: data = (data & 0xff000000) | (word >> 8); signExtended = false;
			case 2: data = (data & 0xffff0000) | (word >> 16); signExtended = false;
			case 3: data = (data & 0xffffff00) | (word >> 24); signExtended = false;
			}
		}
		else
		{
			switch (n)
			{
			case 0: data = (data & 0xffffff00) | (word >> 24); signExtended = false;
			case 1: data = (data & 0xffff0000) | (word >> 16); signExtended = false;
			case 2: data = (data & 0xff000000) | (word >> 8); signExtended = false;
			case 3: data = (data & 0x00000000) | (word >> 0); signExtended = true;
			}
		}

		if (signExtended) ipu.r[rt] = SExt32(data);
		else ipu.r[rt] = upper | data;
	}

	void LWU(int rt, int rs, int16 imm)
	{
		uint64 data;
		if (MemRead(ipu.r[rs] + SImm(imm), 4, out data)) ipu.r[rt] = (uint32)data;
	}

	[Inline] void MFHI(int rd) { ipu.r[rd] = ipu.hi; }
	[Inline] void MFLO(int rd) { ipu.r[rd] = ipu.lo; }
	[Inline] void MTHI(int rs) { ipu.hi = ipu.r[rs]; }
	[Inline] void MTLO(int rs) { ipu.lo = ipu.r[rs]; }

	void MULT(int rs, int rt)
	{
		// using s64 to match hardware behavior when input operands are not properly sign-extended,
		// the hardware behavior appears to be a signed 64-bit by 35-bit multiplication
		int64 a = (int64)ipu.r[rs];
		int64 b = ((int64)ipu.r[rt] << 29) >> 29;
		uint64 result = (uint64)a * (uint64)b;
		ipu.lo = SExt32((uint32)result);
		ipu.hi = SExt32((uint32)(result >> 32));
		Step((5 - 1) * 2);
	}

	void MULTU(int rs, int rt)
	{
		uint64 result = (uint64)(uint32)ipu.r[rs] * (uint64)(uint32)ipu.r[rt];
		ipu.lo = SExt32((uint32)result);
		ipu.hi = SExt32((uint32)(result >> 32));
		Step((5 - 1) * 2);
	}

	[Inline] void NOR(int rd, int rs, int rt) { ipu.r[rd] = ~(ipu.r[rs] | ipu.r[rt]); }
	[Inline] void OR(int rd, int rs, int rt) { ipu.r[rd] = ipu.r[rs] | ipu.r[rt]; }
	[Inline] void ORI(int rt, int rs, uint16 imm) { ipu.r[rt] = ipu.r[rs] | imm; }

	void SB(int rt, int rs, int16 imm)
	{
		MemWrite(ipu.r[rs] + SImm(imm), 1, (uint32)ipu.r[rt]);
	}

	void SC(int rt, int rs, int16 imm)
	{
		if (scc.llbit)
		{
			ipu.r[rt] = MemWrite(ipu.r[rs] + SImm(imm), 4, (uint32)ipu.r[rt]) ? 1 : 0;
		}
		else
		{
			ipu.r[rt] = 0;
		}
	}

	void SCD(int rt, int rs, int16 imm)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		if (scc.llbit)
		{
			ipu.r[rt] = MemWrite(ipu.r[rs] + SImm(imm), 8, ipu.r[rt]) ? 1 : 0;
		}
		else
		{
			ipu.r[rt] = 0;
		}
	}

	void SD(int rt, int rs, int16 imm)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		MemWrite(ipu.r[rs] + SImm(imm), 8, ipu.r[rt]);
	}

	void SDL(int rt, int rs, int16 imm)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 vaddr = ipu.r[rs] + SImm(imm);
		uint64 data = ipu.r[rt];
		uint64 b = vaddr & ~7UL;

		if (LittleEndian)
		{
			switch ((int)(vaddr & 7))
			{
			case 0:
				if (!MemWrite(b | 0, 1, data >> 56)) return;
			case 1:
				if (!MemWrite(b | 0, 2, data >> 48)) return;
			case 2:
				if (!MemWrite(b | 2, 1, data >> 56)) return;
				if (!MemWrite(b | 0, 2, data >> 40)) return;
			case 3:
				if (!MemWrite(b | 0, 4, data >> 32)) return;
			case 4:
				if (!MemWrite(b | 4, 1, data >> 56)) return;
				if (!MemWrite(b | 0, 4, data >> 24)) return;
			case 5:
				if (!MemWrite(b | 4, 2, data >> 48)) return;
				if (!MemWrite(b | 0, 4, data >> 16)) return;
			case 6:
				if (!MemWrite(b | 6, 1, data >> 56)) return;
				if (!MemWrite(b | 4, 2, data >> 40)) return;
				if (!MemWrite(b | 0, 4, data >> 8)) return;
			case 7:
				if (!MemWrite(b | 0, 8, data >> 0)) return;
			}
		}
		else
		{
			switch ((int)(vaddr & 7))
			{
			case 0:
				if (!MemWrite(b | 0, 8, data >> 0)) return;
			case 1:
				if (!MemWrite(b | 1, 1, data >> 56)) return;
				if (!MemWrite(b | 2, 2, data >> 40)) return;
				if (!MemWrite(b | 4, 4, data >> 8)) return;
			case 2:
				if (!MemWrite(b | 2, 2, data >> 48)) return;
				if (!MemWrite(b | 4, 4, data >> 16)) return;
			case 3:
				if (!MemWrite(b | 3, 1, data >> 56)) return;
				if (!MemWrite(b | 4, 4, data >> 24)) return;
			case 4:
				if (!MemWrite(b | 4, 4, data >> 32)) return;
			case 5:
				if (!MemWrite(b | 5, 1, data >> 56)) return;
				if (!MemWrite(b | 6, 2, data >> 40)) return;
			case 6:
				if (!MemWrite(b | 6, 2, data >> 48)) return;
			case 7:
				if (!MemWrite(b | 7, 1, data >> 56)) return;
			}
		}
	}

	void SDR(int rt, int rs, int16 imm)
	{
		if (Reserved64()) { ExcReservedInstruction(); return; }
		uint64 vaddr = ipu.r[rs] + SImm(imm);
		uint64 data = ipu.r[rt];
		uint64 b = vaddr & ~7UL;

		if (LittleEndian)
		{
			switch ((int)(vaddr & 7))
			{
			case 0:
				if (!MemWrite(b | 0, 8, data >> 0)) return;
			case 1:
				if (!MemWrite(b | 4, 4, data >> 24)) return;
				if (!MemWrite(b | 2, 2, data >> 8)) return;
				if (!MemWrite(b | 1, 1, data >> 0)) return;
			case 2:
				if (!MemWrite(b | 4, 4, data >> 16)) return;
				if (!MemWrite(b | 2, 2, data >> 0)) return;
			case 3:
				if (!MemWrite(b | 4, 4, data >> 8)) return;
				if (!MemWrite(b | 3, 1, data >> 0)) return;
			case 4:
				if (!MemWrite(b | 4, 4, data >> 0)) return;
			case 5:
				if (!MemWrite(b | 6, 2, data >> 8)) return;
				if (!MemWrite(b | 5, 1, data >> 0)) return;
			case 6:
				if (!MemWrite(b | 6, 2, data >> 0)) return;
			case 7:
				if (!MemWrite(b | 7, 1, data >> 0)) return;
			}
		}
		else
		{
			switch ((int)(vaddr & 7))
			{
			case 0:
				if (!MemWrite(b | 0, 1, data >> 0)) return;
			case 1:
				if (!MemWrite(b | 0, 2, data >> 0)) return;
			case 2:
				if (!MemWrite(b | 0, 2, data >> 8)) return;
				if (!MemWrite(b | 2, 1, data >> 0)) return;
			case 3:
				if (!MemWrite(b | 0, 4, data >> 0)) return;
			case 4:
				if (!MemWrite(b | 0, 4, data >> 8)) return;
				if (!MemWrite(b | 4, 1, data >> 0)) return;
			case 5:
				if (!MemWrite(b | 0, 4, data >> 16)) return;
				if (!MemWrite(b | 4, 2, data >> 0)) return;
			case 6:
				if (!MemWrite(b | 0, 4, data >> 24)) return;
				if (!MemWrite(b | 4, 2, data >> 8)) return;
				if (!MemWrite(b | 6, 1, data >> 0)) return;
			case 7:
				if (!MemWrite(b | 0, 8, data >> 0)) return;
			}
		}
	}

	void SH(int rt, int rs, int16 imm)
	{
		MemWrite(ipu.r[rs] + SImm(imm), 2, (uint32)ipu.r[rt]);
	}

	[Inline] void SLL(int rd, int rt, int sa) { ipu.r[rd] = SExt32((uint32)ipu.r[rt] << sa); }
	[Inline] void SLLV(int rd, int rt, int rs) { ipu.r[rd] = SExt32((uint32)ipu.r[rt] << ((int)(uint32)ipu.r[rs] & 31)); }
	[Inline] void SLT(int rd, int rs, int rt) { ipu.r[rd] = (int64)ipu.r[rs] < (int64)ipu.r[rt] ? 1 : 0; }
	[Inline] void SLTI(int rt, int rs, int16 imm) { ipu.r[rt] = (int64)ipu.r[rs] < (int64)imm ? 1 : 0; }
	[Inline] void SLTIU(int rt, int rs, int16 imm) { ipu.r[rt] = ipu.r[rs] < SImm(imm) ? 1 : 0; }
	[Inline] void SLTU(int rd, int rs, int rt) { ipu.r[rd] = ipu.r[rs] < ipu.r[rt] ? 1 : 0; }
	[Inline] void SRA(int rd, int rt, int sa) { ipu.r[rd] = SExt32((uint32)((int64)ipu.r[rt] >> sa)); }
	[Inline] void SRAV(int rd, int rt, int rs) { ipu.r[rd] = SExt32((uint32)((int64)ipu.r[rt] >> ((int)(uint32)ipu.r[rs] & 31))); }
	[Inline] void SRL(int rd, int rt, int sa) { ipu.r[rd] = SExt32((uint32)ipu.r[rt] >> sa); }
	[Inline] void SRLV(int rd, int rt, int rs) { ipu.r[rd] = SExt32((uint32)ipu.r[rt] >> ((int)(uint32)ipu.r[rs] & 31)); }

	void SUB(int rd, int rs, int rt)
	{
		uint32 a = (uint32)ipu.r[rs], b = (uint32)ipu.r[rt];
		uint32 d = (uint32)(a - b);
		if (((a ^ b) & (a ^ d) & 0x8000'0000U) != 0) { ExcArithmeticOverflow(); return; }
		ipu.r[rd] = SExt32(d);
	}

	[Inline] void SUBU(int rd, int rs, int rt) { ipu.r[rd] = SExt32((uint32)((uint32)ipu.r[rs] - (uint32)ipu.r[rt])); }

	void SW(int rt, int rs, int16 imm)
	{
		MemWrite(ipu.r[rs] + SImm(imm), 4, (uint32)ipu.r[rt]);
	}

	void SWL(int rt, int rs, int16 imm)
	{
		uint64 vaddr = ipu.r[rs] + SImm(imm);
		uint32 data = (uint32)ipu.r[rt];

		if (LittleEndian)
		{
			uint64 b = vaddr & ~3UL;
			switch ((int)(vaddr & 3))
			{
			case 0:
				if (!MemWrite(b | 0, 1, data >> 24)) return;
			case 1:
				if (!MemWrite(b | 0, 2, data >> 16)) return;
			case 2:
				if (!MemWrite(b | 2, 1, data >> 24)) return;
				if (!MemWrite(b | 0, 2, data >> 8)) return;
			case 3:
				if (!MemWrite(b | 0, 4, data >> 0)) return;
			}
		}
		else
		{
			switch ((int)(vaddr & 3))
			{
			case 0:
				if (!MemWrite(vaddr + 0, 4, data >> 0)) return;
			case 1:
				if (!MemWrite(vaddr + 0, 1, data >> 24)) return;
				if (!MemWrite(vaddr + 1, 2, data >> 8)) return;
			case 2:
				if (!MemWrite(vaddr + 0, 2, data >> 16)) return;
			case 3:
				if (!MemWrite(vaddr + 0, 1, data >> 24)) return;
			}
		}
	}

	void SWR(int rt, int rs, int16 imm)
	{
		uint64 vaddr = ipu.r[rs] + SImm(imm);
		uint32 data = (uint32)ipu.r[rt];

		if (LittleEndian)
		{
			uint64 b = vaddr & ~3UL;
			switch ((int)(vaddr & 3))
			{
			case 0:
				if (!MemWrite(b | 0, 4, data >> 0)) return;
			case 1:
				if (!MemWrite(b | 2, 2, data >> 8)) return;
				if (!MemWrite(b | 1, 1, data >> 0)) return;
			case 2:
				if (!MemWrite(b | 2, 2, data >> 0)) return;
			case 3:
				if (!MemWrite(b | 3, 1, data >> 0)) return;
			}
		}
		else
		{
			switch ((int)(vaddr & 3))
			{
			case 0:
				if (!MemWrite(vaddr + 0, 1, data >> 0, false)) return;
			case 1:
				if (!MemWrite(vaddr + 0, 2, data >> 0, false)) return;
			case 2:
				if (!MemWrite(vaddr + 0, 1, data >> 0, false)) return;
				if (!MemWrite(vaddr - 2, 2, data >> 8, false)) return;
			case 3:
				if (!MemWrite(vaddr + 0, 4, data >> 0, false)) return;
			}
		}
	}

	void SYNC()
	{
		// no operation; for compatibility with R4000-series code
	}

	void SYSCALL()
	{
		ExcSystemCall();
	}

	void TEQ(int rs, int rt) { if (ipu.r[rs] == ipu.r[rt]) ExcTrap(); }
	void TEQI(int rs, int16 imm) { if ((int64)ipu.r[rs] == (int64)imm) ExcTrap(); }
	void TGE(int rs, int rt) { if ((int64)ipu.r[rs] >= (int64)ipu.r[rt]) ExcTrap(); }
	void TGEI(int rs, int16 imm) { if ((int64)ipu.r[rs] >= (int64)imm) ExcTrap(); }
	void TGEIU(int rs, int16 imm) { if (ipu.r[rs] >= SImm(imm)) ExcTrap(); }
	void TGEU(int rs, int rt) { if (ipu.r[rs] >= ipu.r[rt]) ExcTrap(); }
	void TLT(int rs, int rt) { if ((int64)ipu.r[rs] < (int64)ipu.r[rt]) ExcTrap(); }
	void TLTI(int rs, int16 imm) { if ((int64)ipu.r[rs] < (int64)imm) ExcTrap(); }
	void TLTIU(int rs, int16 imm) { if (ipu.r[rs] < SImm(imm)) ExcTrap(); }
	void TLTU(int rs, int rt) { if (ipu.r[rs] < ipu.r[rt]) ExcTrap(); }
	void TNE(int rs, int rt) { if (ipu.r[rs] != ipu.r[rt]) ExcTrap(); }
	void TNEI(int rs, int16 imm) { if ((int64)ipu.r[rs] != (int64)imm) ExcTrap(); }

	[Inline] void XOR(int rd, int rs, int rt) { ipu.r[rd] = ipu.r[rs] ^ ipu.r[rt]; }
	[Inline] void XORI(int rt, int rs, uint16 imm) { ipu.r[rt] = ipu.r[rs] ^ imm; }
}
