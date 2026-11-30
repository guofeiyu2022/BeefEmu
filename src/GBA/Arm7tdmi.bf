// Ported from ares (ISC license), ares/component/processor/arm7tdmi/*
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// ARMv4 (ARM7TDMI). ares fills a 4096-entry ARM table and a 65536-entry Thumb table with
// std::function objects from bit patterns. Here the same loops fill byte tables of instruction
// "kinds"; the arguments are decoded from the opcode when the instruction runs.
using System;

namespace BeefEmu.GBA;

class Psr
{
	public const uint32 USR = 0x10; // user
	public const uint32 FIQ = 0x11; // fast interrupt
	public const uint32 IRQ = 0x12; // interrupt
	public const uint32 SVC = 0x13; // service
	public const uint32 ABT = 0x17; // abort
	public const uint32 UND = 0x1b; // undefined
	public const uint32 SYS = 0x1f; // system

	public uint32 m;   // n5 mode
	public bool t;     // thumb
	public bool f;     // fiq disable
	public bool i;     // irq disable
	public bool v;     // overflow
	public bool c;     // carry
	public bool z;     // zero
	public bool n;     // negative
	public bool readOnly;

	public uint32 Value
	{
		get
		{
			return (m << 0) | (1U << 4) | (t ? 1U << 5 : 0U) | (f ? 1U << 6 : 0U) | (i ? 1U << 7 : 0U)
				| (v ? 1U << 28 : 0U) | (c ? 1U << 29 : 0U) | (z ? 1U << 30 : 0U) | (n ? 1U << 31 : 0U);
		}
	}

	// PSR::operator=(n32): replace everything
	public void Assign(uint32 data) { Set(0xf, data); }

	public void Set(uint32 field, uint32 data)
	{
		if (readOnly) return;
		if ((field & 1) != 0)
		{
			m = (data & 0x1f) | 0x10;
			t = ((data >> 5) & 1) != 0;
			f = ((data >> 6) & 1) != 0;
			i = ((data >> 7) & 1) != 0;
		}
		if ((field & 8) != 0)
		{
			v = ((data >> 28) & 1) != 0;
			c = ((data >> 29) & 1) != 0;
			z = ((data >> 30) & 1) != 0;
			n = ((data >> 31) & 1) != 0;
		}
	}

	public void Reset()
	{
		m = 0; t = false; f = false; i = false; v = false; c = false; z = false; n = false;
	}
}

class PipeStage
{
	public uint32 address;
	public uint32 instruction;
	public bool thumb; // not used by fetch stage
	public bool irq;   // not used by fetch stage

	public void CopyFrom(PipeStage o)
	{
		address = o.address; instruction = o.instruction; thumb = o.thumb; irq = o.irq;
	}

	public void Reset() { address = 0; instruction = 0; thumb = false; irq = false; }
}

abstract class Arm7tdmi
{
	public const uint32 Load = 1 << 0;      // load operation
	public const uint32 Store = 1 << 1;     // store operation
	public const uint32 Prefetch = 1 << 2;  // instruction fetch
	public const uint32 Byte = 1 << 3;      // 8-bit access
	public const uint32 Half = 1 << 4;      // 16-bit access
	public const uint32 Word = 1 << 5;      // 32-bit access
	public const uint32 Signed = 1 << 6;    // sign-extend

	enum ArmKind : uint8
	{
		Branch, BranchExchangeRegister, CoprocessorDataProcessing, DataImmediate, DataImmediateShift,
		DataRegisterShift, MemorySwap, MoveHalfImmediate, MoveHalfRegister, MoveImmediateOffset,
		MoveMultiple, MoveRegisterOffset, MoveSignedImmediate, MoveSignedRegister,
		MoveToCoprocessorFromRegister, MoveToRegisterFromCoprocessor, MoveToRegisterFromRegister,
		MoveToRegisterFromStatus, MoveToStatusFromImmediate, MoveToStatusFromRegister, Multiply,
		MultiplyLong, SoftwareInterrupt, Undefined,
		Unbound = 255
	}

	enum ThumbKind : uint8
	{
		ALU, ALUExtended, AddRegister, AdjustImmediate, AdjustRegister, AdjustStack, BranchExchange,
		BranchFarPrefix, BranchFarSuffix, BranchNear, BranchTest, Immediate, LoadLiteral,
		MoveByteImmediate, MoveHalfImmediate, MoveMultiple, MoveRegisterOffset, MoveStack,
		MoveWordImmediate, ShiftImmediate, SoftwareInterrupt, StackMultiple, Undefined,
		Unbound = 255
	}

	static uint8[4096] sArmKind;
	static uint8[65536] sThumbKind;

	protected abstract void Step(uint32 clocks);
	protected abstract void Sleep();
	protected abstract uint32 Get(uint32 mode, uint32 address);
	protected abstract void Set(uint32 mode, uint32 address, uint32 word);
	protected virtual void Lock() {}
	protected virtual void Unlock() {}

	// ---- processor state -------------------------------------------------------------------
	uint32[16] mR;        // r0-r15 (user/system view; r8-r12 shared with all but FIQ)
	uint32[7] mFiq;       // r8-r14
	uint32[2] mIrqRegs;   // r13, r14
	uint32[2] mSvc;
	uint32[2] mAbt;
	uint32[2] mUnd;
	uint32 mRNull;        // used when no register is mapped to r13/r14

	public Psr mCpsr = new .() ~ delete _;
	Psr mSpsrFiq = new .() ~ delete _;
	Psr mSpsrIrq = new .() ~ delete _;
	Psr mSpsrSvc = new .() ~ delete _;
	Psr mSpsrAbt = new .() ~ delete _;
	Psr mSpsrUnd = new .() ~ delete _;
	Psr mSpsrNull = new .() ~ delete _;

	public bool mPipeReload = true;
	public PipeStage mFetch = new .() ~ delete _;
	public PipeStage mDecode = new .() ~ delete _;
	public PipeStage mExecute = new .() ~ delete _;

	uint32 mOpcode;
	bool mCarry;
	public bool mIrq;       // interrupt line, set by the host
	public bool mNonsequential;

	static this()
	{
		BuildArmTable();
		BuildThumbTable();
	}

	public void PowerCore()
	{
		for (int i < 16) mR[i] = 0;
		for (int i < 7) mFiq[i] = 0;
		for (int i < 2) { mIrqRegs[i] = 0; mSvc[i] = 0; mAbt[i] = 0; mUnd[i] = 0; }
		mRNull = 0;
		mCpsr.Reset();
		mSpsrFiq.Reset(); mSpsrIrq.Reset(); mSpsrSvc.Reset(); mSpsrAbt.Reset(); mSpsrUnd.Reset();
		mSpsrNull.Reset();
		mSpsrNull.readOnly = true;
		mPipeReload = true;
		mFetch.Reset(); mDecode.Reset(); mExecute.Reset();
		mCarry = false;
		mIrq = false;
		mCpsr.f = true;
		Exception(Psr.SVC, 0x00);
	}

	// ---- registers.cpp ---------------------------------------------------------------------

	ref uint32 RRef(int index)
	{
		switch (index)
		{
		case 8: if (mCpsr.m == Psr.FIQ) return ref mFiq[0]; return ref mR[8];
		case 9: if (mCpsr.m == Psr.FIQ) return ref mFiq[1]; return ref mR[9];
		case 10: if (mCpsr.m == Psr.FIQ) return ref mFiq[2]; return ref mR[10];
		case 11: if (mCpsr.m == Psr.FIQ) return ref mFiq[3]; return ref mR[11];
		case 12: if (mCpsr.m == Psr.FIQ) return ref mFiq[4]; return ref mR[12];
		case 13:
			switch (mCpsr.m)
			{
			case Psr.USR, Psr.SYS: return ref mR[13];
			case Psr.FIQ: return ref mFiq[5];
			case Psr.IRQ: return ref mIrqRegs[0];
			case Psr.SVC: return ref mSvc[0];
			case Psr.ABT: return ref mAbt[0];
			case Psr.UND: return ref mUnd[0];
			default: return ref mRNull;
			}
		case 14:
			switch (mCpsr.m)
			{
			case Psr.USR, Psr.SYS: return ref mR[14];
			case Psr.FIQ: return ref mFiq[6];
			case Psr.IRQ: return ref mIrqRegs[1];
			case Psr.SVC: return ref mSvc[1];
			case Psr.ABT: return ref mAbt[1];
			case Psr.UND: return ref mUnd[1];
			default: return ref mRNull;
			}
		default: return ref mR[index];
		}
	}

	[Inline] public uint32 R(int index) => RRef(index);

	// GPR::operator=(n32): r15 aligns itself and flushes the pipeline; rNULL always reads 0.
	public void SetR(int index, uint32 value)
	{
		RRef(index) = value;
		if (index == 15)
		{
			mR[15] &= ~1U;
			mPipeReload = true;
		}
		mRNull = 0;
	}

	Psr Spsr()
	{
		switch (mCpsr.m)
		{
		case Psr.FIQ: return mSpsrFiq;
		case Psr.IRQ: return mSpsrIrq;
		case Psr.SVC: return mSpsrSvc;
		case Psr.ABT: return mSpsrAbt;
		case Psr.UND: return mSpsrUnd;
		default: return mSpsrNull;
		}
	}

	bool Privileged => mCpsr.m != Psr.USR;
	bool IsException => Privileged && mCpsr.m != Psr.SYS;

	// ---- memory.cpp ------------------------------------------------------------------------

	protected void Idle()
	{
		EndBurst();
		Sleep();
	}

	protected uint32 Read(uint32 mode, uint32 address)
	{
		uint32 word = Get(mode, address);
		mNonsequential = false; // allows burst transfer to continue
		return word;
	}

	protected uint32 Load32(uint32 mode, uint32 address)
	{
		var address;
		EndBurst();
		uint32 word = Get(Load | mode, address);
		if ((mode & Half) != 0)
		{
			address &= 1;
			word = (mode & Signed) != 0 ? (uint32)(int32)(int16)word : (uint32)(uint16)word;
		}
		if ((mode & Byte) != 0)
		{
			address &= 0;
			word = (mode & Signed) != 0 ? (uint32)(int32)(int8)word : (uint32)(uint8)word;
		}
		if ((mode & Signed) != 0)
			word = Asr(word, (address & 3) << 3);
		else
			word = Ror(word, (address & 3) << 3);
		return word;
	}

	protected void Write(uint32 mode, uint32 address, uint32 word)
	{
		Set(mode, address, word);
		mNonsequential = false; // allows burst transfer to continue
	}

	protected void Store32(uint32 mode, uint32 address, uint32 word)
	{
		var word;
		EndBurst();
		if ((mode & Half) != 0) { word &= 0xffff; word |= word << 16; }
		if ((mode & Byte) != 0) { word &= 0xff; word |= word << 8; word |= word << 16; }
		Set(Store | mode, address, word);
	}

	protected void EndBurst() { mNonsequential = true; }

	// ---- algorithms.cpp --------------------------------------------------------------------

	uint32 Add(uint32 source, uint32 modify, bool carry)
	{
		uint32 result = source + modify + (carry ? 1U : 0U);
		if (mCpsr.t || ((mOpcode >> 20) & 1) != 0)
		{
			uint32 overflow = ~(source ^ modify) & (source ^ result);
			mCpsr.v = (overflow & (1U << 31)) != 0;
			mCpsr.c = ((overflow ^ source ^ modify ^ result) & (1U << 31)) != 0;
			mCpsr.z = result == 0;
			mCpsr.n = (result >> 31) != 0;
		}
		return result;
	}

	uint32 Sub(uint32 source, uint32 modify, bool carry) => Add(source, ~modify, carry);

	uint32 Asr(uint32 source, uint32 shift)
	{
		var source;
		var shift;
		shift &= 0xff;
		mCarry = mCpsr.c;
		if (shift == 0) return source;
		mCarry = shift > 32 ? (source & (1U << 31)) != 0 : (source & (1U << (int)(shift - 1))) != 0;
		source = shift > 31 ? (uint32)((int32)source >> 31) : (uint32)((int32)source >> (int)shift);
		return source;
	}

	uint32 Bit(uint32 result)
	{
		if (mCpsr.t || ((mOpcode >> 20) & 1) != 0)
		{
			mCpsr.c = mCarry;
			mCpsr.z = result == 0;
			mCpsr.n = (result >> 31) != 0;
		}
		return result;
	}

	uint32 Lsl(uint32 source, uint32 shift)
	{
		var source;
		var shift;
		shift &= 0xff;
		mCarry = mCpsr.c;
		if (shift == 0) return source;
		mCarry = shift > 32 ? false : (source & (1U << (int)(32 - shift))) != 0;
		source = shift > 31 ? 0 : source << (int)shift;
		return source;
	}

	uint32 Lsr(uint32 source, uint32 shift)
	{
		var source;
		var shift;
		shift &= 0xff;
		mCarry = mCpsr.c;
		if (shift == 0) return source;
		mCarry = shift > 32 ? false : (source & (1U << (int)(shift - 1))) != 0;
		source = shift > 31 ? 0 : source >> (int)shift;
		return source;
	}

	uint32 Mul(uint32 product, uint32 multiplicand, uint32 multiplier)
	{
		var product;
		Idle();
		if ((multiplier >> 8) != 0 && (multiplier >> 8) != 0xffffff) Idle();
		if ((multiplier >> 16) != 0 && (multiplier >> 16) != 0xffff) Idle();
		if ((multiplier >> 24) != 0 && (multiplier >> 24) != 0xff) Idle();
		product += multiplicand * multiplier;
		if (mCpsr.t || ((mOpcode >> 20) & 1) != 0)
		{
			mCpsr.z = product == 0;
			mCpsr.n = (product >> 31) != 0;
		}
		return product;
	}

	uint32 Ror(uint32 source, uint32 shift)
	{
		var source;
		var shift;
		shift &= 0xff;
		mCarry = mCpsr.c;
		if (shift == 0) return source;
		shift &= 31;
		if (shift != 0) source = (source << (int)(32 - shift)) | (source >> (int)shift);
		mCarry = (source & (1U << 31)) != 0;
		return source;
	}

	uint32 Rrx(uint32 source)
	{
		mCarry = (source & 1) != 0;
		return ((mCpsr.c ? 1U : 0U) << 31) | (source >> 1);
	}

	bool Tst(uint32 mode)
	{
		switch (mode)
		{
		case 0: return mCpsr.z;                              // EQ
		case 1: return !mCpsr.z;                             // NE
		case 2: return mCpsr.c;                              // CS
		case 3: return !mCpsr.c;                             // CC
		case 4: return mCpsr.n;                              // MI
		case 5: return !mCpsr.n;                             // PL
		case 6: return mCpsr.v;                              // VS
		case 7: return !mCpsr.v;                             // VC
		case 8: return mCpsr.c && !mCpsr.z;                  // HI
		case 9: return !mCpsr.c || mCpsr.z;                  // LS
		case 10: return mCpsr.n == mCpsr.v;                  // GE
		case 11: return mCpsr.n != mCpsr.v;                  // LT
		case 12: return !mCpsr.z && mCpsr.n == mCpsr.v;      // GT
		case 13: return mCpsr.z || mCpsr.n != mCpsr.v;       // LE
		case 14: return true;                                // AL
		default: return false;                               // NV
		}
	}

	// ---- instruction.cpp -------------------------------------------------------------------

	void Reload()
	{
		uint32 size = !mCpsr.t ? Word : Half;
		mPipeReload = false;
		EndBurst();
		mFetch.address = mR[15];
		mFetch.instruction = Read(Prefetch | size, mFetch.address);
		FetchStage();
	}

	void FetchStage()
	{
		mExecute.CopyFrom(mDecode);
		mExecute.irq = mExecute.irq & mIrq;
		mDecode.CopyFrom(mFetch);
		mDecode.thumb = mCpsr.t;
		mDecode.irq = !mCpsr.i;

		uint32 size = !mCpsr.t ? Word : Half;
		mR[15] += size >> 3;
		mFetch.address = mR[15];
		mFetch.instruction = Read(Prefetch | size, mFetch.address);
	}

	public void Instruction()
	{
		if (mPipeReload) Reload();
		FetchStage();

		if (mExecute.irq)
		{
			Exception(Psr.IRQ, 0x18);
			if (mExecute.thumb) RRef(14) += 2;
			return;
		}

		mOpcode = mExecute.instruction;
		if (!mExecute.thumb)
		{
			if (!Tst(mOpcode >> 28)) return;
			uint32 index = ((mOpcode & 0x0ff00000) >> 16) | ((mOpcode & 0x000000f0) >> 4);
			ExecArm((ArmKind)sArmKind[index], mOpcode);
		}
		else
		{
			ExecThumb((ThumbKind)sThumbKind[(uint16)mOpcode], (uint16)mOpcode);
		}
	}

	void Exception(uint32 mode, uint32 address)
	{
		uint32 psr = mCpsr.Value;
		mCpsr.m = mode;
		Spsr().Assign(psr);
		mCpsr.t = false;
		if (mCpsr.m == Psr.FIQ) mCpsr.f = true;
		mCpsr.i = true;
		SetR(14, mDecode.address);
		SetR(15, address);
	}

	// ---- decode tables (armInitialize / thumbInitialize) -----------------------------------

	// bit::test("...."): value of the '1' characters; every other character counts as 0.
	static uint32 Pat(StringView s)
	{
		uint32 v = 0;
		for (let c in s)
		{
			if (c == ' ') continue;
			v = (v << 1) | (c == '1' ? 1U : 0U);
		}
		return v;
	}

	static void BindArm(uint32 id, ArmKind kind)
	{
		uint32 index = ((id & 0x0ff00000) >> 16) | ((id & 0x000000f0) >> 4);
		Runtime.Assert(sArmKind[index] == (uint8)ArmKind.Unbound, "ARM encoding bound twice");
		sArmKind[index] = (uint8)kind;
	}

	static void BuildArmTable()
	{
		for (int i < 4096) sArmKind[i] = (uint8)ArmKind.Unbound;
		uint32 opcode;

		for (uint32 lo < 16) for (uint32 hi < 16) for (uint32 link < 2)
		{
			opcode = Pat(".... 101? ???? ???? ???? ???? ???? ????") | lo << 4 | hi << 20 | link << 24;
			BindArm(opcode, .Branch);
		}

		for (uint32 u < 8) for (uint32 mode < 2)
		{
			opcode = Pat(".... 0001 0??0 ???? ???? ---- 0??1 ????") | (u & 3) << 5 | (u >> 2) << 21 | mode << 22;
			BindArm(opcode, .BranchExchangeRegister);
		}

		for (uint32 op2 < 8) for (uint32 op1 < 16)
		{
			opcode = Pat(".... 1110 ???? ???? ???? ???? ???0 ????") | op2 << 5 | op1 << 20;
			BindArm(opcode, .CoprocessorDataProcessing);
		}

		for (uint32 shiftHi < 16) for (uint32 save < 2) for (uint32 mode < 16)
		{
			if (mode >= 8 && mode <= 11 && save == 0) continue; // TST, TEQ, CMP, CMN
			opcode = Pat(".... 001? ???? ???? ???? ???? ???? ????") | shiftHi << 4 | save << 20 | mode << 21;
			BindArm(opcode, .DataImmediate);
		}

		for (uint32 type < 4) for (uint32 shiftLo < 2) for (uint32 save < 2) for (uint32 mode < 16)
		{
			if (mode >= 8 && mode <= 11 && save == 0) continue;
			opcode = Pat(".... 000? ???? ???? ???? ???? ???0 ????") | type << 5 | shiftLo << 7 | save << 20 | mode << 21;
			BindArm(opcode, .DataImmediateShift);
		}

		for (uint32 type < 4) for (uint32 save < 2) for (uint32 mode < 16)
		{
			if (mode >= 8 && mode <= 11 && save == 0) continue;
			opcode = Pat(".... 000? ???? ???? ???? ???? 0??1 ????") | type << 5 | save << 20 | mode << 21;
			BindArm(opcode, .DataRegisterShift);
		}

		for (uint32 u < 8) for (uint32 byte < 2)
		{
			opcode = Pat(".... 0001 ???? ???? ???? ---- 1001 ????") | (u & 3) << 20 | byte << 22 | (u >> 2) << 23;
			BindArm(opcode, .MemorySwap);
		}

		for (uint32 mode < 2) for (uint32 wb < 2) for (uint32 up < 2) for (uint32 pre < 2)
		{
			opcode = Pat(".... 000? ?1?? ???? ???? ???? 1011 ????") | mode << 20 | wb << 21 | up << 23 | pre << 24;
			BindArm(opcode, .MoveHalfImmediate);
		}

		for (uint32 mode < 2) for (uint32 wb < 2) for (uint32 up < 2) for (uint32 pre < 2)
		{
			opcode = Pat(".... 000? ?0?? ???? ???? ---- 1011 ????") | mode << 20 | wb << 21 | up << 23 | pre << 24;
			BindArm(opcode, .MoveHalfRegister);
		}

		for (uint32 part < 16) for (uint32 mode < 2) for (uint32 wb < 2) for (uint32 byte < 2) for (uint32 up < 2) for (uint32 pre < 2)
		{
			opcode = Pat(".... 010? ???? ???? ???? ???? ???? ????")
				| part << 4 | mode << 20 | wb << 21 | byte << 22 | up << 23 | pre << 24;
			BindArm(opcode, .MoveImmediateOffset);
		}

		for (uint32 part < 16) for (uint32 mode < 2) for (uint32 wb < 2) for (uint32 type < 2) for (uint32 up < 2) for (uint32 pre < 2)
		{
			opcode = Pat(".... 100? ???? ???? ???? ???? ???? ????")
				| part << 4 | mode << 20 | wb << 21 | type << 22 | up << 23 | pre << 24;
			BindArm(opcode, .MoveMultiple);
		}

		for (uint32 type < 4) for (uint32 shiftLo < 2) for (uint32 mode < 2) for (uint32 wb < 2) for (uint32 byte < 2) for (uint32 up < 2) for (uint32 pre < 2)
		{
			opcode = Pat(".... 011? ???? ???? ???? ???? ???0 ????")
				| type << 5 | shiftLo << 7 | mode << 20 | wb << 21 | byte << 22 | up << 23 | pre << 24;
			BindArm(opcode, .MoveRegisterOffset);
		}

		for (uint32 half < 2) for (uint32 mode < 2) for (uint32 wb < 2) for (uint32 up < 2) for (uint32 pre < 2)
		{
			opcode = Pat(".... 000? ?1?? ???? ???? ???? 11?1 ????") | half << 5 | mode << 20 | wb << 21 | up << 23 | pre << 24;
			BindArm(opcode, .MoveSignedImmediate);
		}

		for (uint32 half < 2) for (uint32 mode < 2) for (uint32 wb < 2) for (uint32 up < 2) for (uint32 pre < 2)
		{
			opcode = Pat(".... 000? ?0?? ???? ???? ---- 11?1 ????") | half << 5 | mode << 20 | wb << 21 | up << 23 | pre << 24;
			BindArm(opcode, .MoveSignedRegister);
		}

		for (uint32 op2 < 8) for (uint32 op1 < 8)
		{
			opcode = Pat(".... 1110 ???0 ???? ???? ???? ???1 ????") | op2 << 5 | op1 << 21;
			BindArm(opcode, .MoveToCoprocessorFromRegister);
		}

		for (uint32 op2 < 8) for (uint32 op1 < 8)
		{
			opcode = Pat(".... 1110 ???1 ???? ???? ???? ???1 ????") | op2 << 5 | op1 << 21;
			BindArm(opcode, .MoveToRegisterFromCoprocessor);
		}

		for (uint32 u < 32)
		{
			// undocumented instruction, equivalent to "mov rd, rn"
			opcode = Pat(".... 0011 0?00 ???? ???? ---- ???? ----") | (u & 15) << 4 | (u >> 4) << 22;
			BindArm(opcode, .MoveToRegisterFromRegister);
		}

		for (uint32 u < 8) for (uint32 mode < 2)
		{
			opcode = Pat(".... 0001 0?00 ---- ???? ---- ???0 ----") | u << 5 | mode << 22;
			BindArm(opcode, .MoveToRegisterFromStatus);
		}

		for (uint32 immHi < 16) for (uint32 mode < 2)
		{
			opcode = Pat(".... 0011 0?10 ???? ---- ???? ???? ????") | immHi << 4 | mode << 22;
			BindArm(opcode, .MoveToStatusFromImmediate);
		}

		for (uint32 type < 4) for (uint32 shiftLo < 2) for (uint32 mode < 2)
		{
			opcode = Pat(".... 0001 0?10 ???? ---- ???? ???0 ????") | type << 5 | shiftLo << 7 | mode << 22;
			BindArm(opcode, .MoveToStatusFromRegister);
		}

		for (uint32 save < 2) for (uint32 acc < 2) for (uint32 u < 2)
		{
			opcode = Pat(".... 0000 0??? ???? ???? ???? 1001 ????") | save << 20 | acc << 21 | u << 22;
			BindArm(opcode, .Multiply);
		}

		for (uint32 save < 2) for (uint32 acc < 2) for (uint32 sign < 2)
		{
			opcode = Pat(".... 0000 1??? ???? ???? ???? 1001 ????") | save << 20 | acc << 21 | sign << 22;
			BindArm(opcode, .MultiplyLong);
		}

		for (uint32 lo < 16) for (uint32 hi < 16)
		{
			opcode = Pat(".... 1111 ???? ???? ???? ???? ???? ????") | lo << 4 | hi << 20;
			BindArm(opcode, .SoftwareInterrupt);
		}

		for (uint32 u < 256)
		{
			// architecturally undefined
			opcode = Pat(".... 011? ???? ---- ---- ---- ???1 ----") | (u & 7) << 5 | (u >> 3) << 20;
			BindArm(opcode, .Undefined);
		}
		for (uint32 u < 256)
		{
			// load to coprocessor
			opcode = Pat(".... 110? ???1 ---- ---- ---- ???? ----") | (u & 15) << 4 | (u >> 4) << 21;
			BindArm(opcode, .Undefined);
		}
		for (uint32 u < 256)
		{
			// store from coprocessor
			opcode = Pat(".... 110? ???0 ---- ---- ---- ???? ----") | (u & 15) << 4 | (u >> 4) << 21;
			BindArm(opcode, .Undefined);
		}

		for (int i < 4096)
			Runtime.Assert(sArmKind[i] != (uint8)ArmKind.Unbound, "ARM encoding left unbound");
	}

	static void BindThumb(uint32 id, ThumbKind kind)
	{
		Runtime.Assert(sThumbKind[id] == (uint8)ThumbKind.Unbound, "Thumb encoding bound twice");
		sThumbKind[id] = (uint8)kind;
	}

	static void BuildThumbTable()
	{
		for (int i < 65536) sThumbKind[i] = (uint8)ThumbKind.Unbound;
		uint32 opcode;

		for (uint32 d < 8) for (uint32 m < 8) for (uint32 mode < 16)
		{
			opcode = Pat("0100 00?? ???? ????") | d << 0 | m << 3 | mode << 6;
			BindThumb(opcode, .ALU);
		}

		for (uint32 d < 16) for (uint32 m < 16) for (uint32 mode < 4)
		{
			if (mode == 3) continue;
			opcode = Pat("0100 01?? ???? ????") | (d & 7) << 0 | m << 3 | (d >> 3) << 7 | mode << 8;
			BindThumb(opcode, .ALUExtended);
		}

		for (uint32 imm < 256) for (uint32 d < 8) for (uint32 mode < 2)
		{
			opcode = Pat("1010 ???? ???? ????") | imm << 0 | d << 8 | mode << 11;
			BindThumb(opcode, .AddRegister);
		}

		for (uint32 d < 8) for (uint32 n < 8) for (uint32 imm < 8) for (uint32 mode < 2)
		{
			opcode = Pat("0001 11?? ???? ????") | d << 0 | n << 3 | imm << 6 | mode << 9;
			BindThumb(opcode, .AdjustImmediate);
		}

		for (uint32 d < 8) for (uint32 n < 8) for (uint32 m < 8) for (uint32 mode < 2)
		{
			opcode = Pat("0001 10?? ???? ????") | d << 0 | n << 3 | m << 6 | mode << 9;
			BindThumb(opcode, .AdjustRegister);
		}

		for (uint32 imm < 128) for (uint32 mode < 2)
		{
			opcode = Pat("1011 0000 ???? ????") | imm << 0 | mode << 7;
			BindThumb(opcode, .AdjustStack);
		}

		for (uint32 u < 16) for (uint32 m < 16)
		{
			opcode = Pat("0100 0111 ???? ?---") | (u & 7) << 0 | m << 3 | (u >> 3) << 7;
			BindThumb(opcode, .BranchExchange);
		}

		for (uint32 disp < 2048) BindThumb(Pat("1111 0??? ???? ????") | disp, .BranchFarPrefix);
		for (uint32 disp < 2048) BindThumb(Pat("1111 1??? ???? ????") | disp, .BranchFarSuffix);
		for (uint32 disp < 2048) BindThumb(Pat("1110 0??? ???? ????") | disp, .BranchNear);

		for (uint32 disp < 256) for (uint32 cond < 16)
		{
			if (cond == 14) continue; // BAL
			if (cond == 15) continue; // BNV
			opcode = Pat("1101 ???? ???? ????") | disp << 0 | cond << 8;
			BindThumb(opcode, .BranchTest);
		}

		for (uint32 imm < 256) for (uint32 d < 8) for (uint32 mode < 4)
		{
			opcode = Pat("001? ???? ???? ????") | imm << 0 | d << 8 | mode << 11;
			BindThumb(opcode, .Immediate);
		}

		for (uint32 disp < 256) for (uint32 d < 8)
		{
			opcode = Pat("0100 1??? ???? ????") | disp << 0 | d << 8;
			BindThumb(opcode, .LoadLiteral);
		}

		for (uint32 d < 8) for (uint32 n < 8) for (uint32 imm < 32) for (uint32 mode < 2)
		{
			opcode = Pat("0111 ???? ???? ????") | d << 0 | n << 3 | imm << 6 | mode << 11;
			BindThumb(opcode, .MoveByteImmediate);
		}

		for (uint32 d < 8) for (uint32 n < 8) for (uint32 imm < 32) for (uint32 mode < 2)
		{
			opcode = Pat("1000 ???? ???? ????") | d << 0 | n << 3 | imm << 6 | mode << 11;
			BindThumb(opcode, .MoveHalfImmediate);
		}

		for (uint32 list < 256) for (uint32 n < 8) for (uint32 mode < 2)
		{
			opcode = Pat("1100 ???? ???? ????") | list << 0 | n << 8 | mode << 11;
			BindThumb(opcode, .MoveMultiple);
		}

		for (uint32 d < 8) for (uint32 n < 8) for (uint32 m < 8) for (uint32 mode < 8)
		{
			opcode = Pat("0101 ???? ???? ????") | d << 0 | n << 3 | m << 6 | mode << 9;
			BindThumb(opcode, .MoveRegisterOffset);
		}

		for (uint32 imm < 256) for (uint32 d < 8) for (uint32 mode < 2)
		{
			opcode = Pat("1001 ???? ???? ????") | imm << 0 | d << 8 | mode << 11;
			BindThumb(opcode, .MoveStack);
		}

		for (uint32 d < 8) for (uint32 n < 8) for (uint32 offset < 32) for (uint32 mode < 2)
		{
			opcode = Pat("0110 ???? ???? ????") | d << 0 | n << 3 | offset << 6 | mode << 11;
			BindThumb(opcode, .MoveWordImmediate);
		}

		for (uint32 d < 8) for (uint32 m < 8) for (uint32 imm < 32) for (uint32 mode < 4)
		{
			if (mode == 3) continue;
			opcode = Pat("000? ???? ???? ????") | d << 0 | m << 3 | imm << 6 | mode << 11;
			BindThumb(opcode, .ShiftImmediate);
		}

		for (uint32 imm < 256)
			BindThumb(Pat("1101 1111 ???? ????") | imm, .SoftwareInterrupt);

		for (uint32 list < 256) for (uint32 lrpc < 2) for (uint32 mode < 2)
		{
			opcode = Pat("1011 ?10? ???? ????") | list << 0 | lrpc << 8 | mode << 11;
			BindThumb(opcode, .StackMultiple);
		}

		for (uint32 id < 65536)
		{
			if (sThumbKind[id] != (uint8)ThumbKind.Unbound) continue;
			BindThumb(id, .Undefined);
		}
	}

	// ---- instructions-arm.cpp --------------------------------------------------------------

	void ArmALU(uint32 mode, uint32 d, uint32 rn, uint32 rm)
	{
		switch (mode)
		{
		case 0: SetR((int)d, Bit(rn & rm));                // AND
		case 1: SetR((int)d, Bit(rn ^ rm));                // EOR
		case 2: SetR((int)d, Sub(rn, rm, true));           // SUB
		case 3: SetR((int)d, Sub(rm, rn, true));           // RSB
		case 4: SetR((int)d, Add(rn, rm, false));          // ADD
		case 5: SetR((int)d, Add(rn, rm, mCpsr.c));        // ADC
		case 6: SetR((int)d, Sub(rn, rm, mCpsr.c));        // SBC
		case 7: SetR((int)d, Sub(rm, rn, mCpsr.c));        // RSC
		case 8: Bit(rn & rm);                              // TST
		case 9: Bit(rn ^ rm);                              // TEQ
		case 10: Sub(rn, rm, true);                        // CMP
		case 11: Add(rn, rm, false);                       // CMN
		case 12: SetR((int)d, Bit(rn | rm));               // ORR
		case 13: SetR((int)d, Bit(rm));                    // MOV
		case 14: SetR((int)d, Bit(rn & ~rm));              // BIC
		default: SetR((int)d, Bit(~rm));                   // MVN
		}

		if (IsException && d == 15 && ((mOpcode >> 20) & 1) != 0)
			mCpsr.Assign(Spsr().Value);
	}

	void ArmMoveToStatus(uint32 field, bool mode, uint32 data)
	{
		var field;
		if (mode)
		{
			Spsr().Set(field, data);
		}
		else
		{
			if (!Privileged) field &= ~1U;
			mCpsr.Set(field, data);
			if (mCpsr.t) mR[15] += 2;
		}
	}

	uint32 ShiftByType(uint32 type, uint32 rm, uint32 shift)
	{
		switch (type)
		{
		case 0: return Lsl(rm, shift);
		case 1: return Lsr(rm, shift != 0 ? shift : 32);
		case 2: return Asr(rm, shift != 0 ? shift : 32);
		default: return shift != 0 ? Ror(rm, shift) : Rrx(rm);
		}
	}

	static uint32 Bits(uint32 v, int lo, int hi) => (v >> lo) & ((1U << (hi - lo + 1)) - 1);
	static bool BitSet(uint32 v, int bit) => ((v >> bit) & 1) != 0;

	void ExecArm(ArmKind kind, uint32 opcode)
	{
		switch (kind)
		{
		case .Branch:
			{
				int32 displacement = (int32)(opcode << 8) >> 8; // i24
				bool link = BitSet(opcode, 24);
				if (link) SetR(14, mR[15] - 4);
				SetR(15, mR[15] + (uint32)(displacement * 4));
			}
		case .BranchExchangeRegister:
			{
				uint32 m = Bits(opcode, 0, 3), d = Bits(opcode, 12, 15), field = Bits(opcode, 16, 19);
				bool mode = BitSet(opcode, 22);
				uint32 address = R((int)m);
				if ((field & 0b1001) == 0b1001)
				{
					Psr psr = mode ? Spsr() : mCpsr;
					psr.t = (address & 1) != 0;
				}
				else
				{
					ArmMoveToStatus(field, mode, address);
				}
				SetR((int)d, address);
			}
		case .CoprocessorDataProcessing, .MoveToCoprocessorFromRegister, .MoveToRegisterFromCoprocessor:
			// the GBA has no coprocessors bound
			ArmUndefined();
		case .DataImmediate:
			{
				uint32 imm = Bits(opcode, 0, 7), shift = Bits(opcode, 8, 11), d = Bits(opcode, 12, 15), n = Bits(opcode, 16, 19);
				uint32 mode = Bits(opcode, 21, 24);
				uint32 rn = R((int)n);
				uint32 data = imm;
				mCarry = mCpsr.c;
				if (shift != 0) data = Ror(data, shift << 1);
				ArmALU(mode, d, rn, data);
			}
		case .DataImmediateShift:
			{
				uint32 m = Bits(opcode, 0, 3), type = Bits(opcode, 5, 6), shift = Bits(opcode, 7, 11);
				uint32 d = Bits(opcode, 12, 15), n = Bits(opcode, 16, 19), mode = Bits(opcode, 21, 24);
				uint32 rn = R((int)n);
				uint32 rm = R((int)m);
				mCarry = mCpsr.c;
				rm = ShiftByType(type, rm, shift);
				ArmALU(mode, d, rn, rm);
			}
		case .DataRegisterShift:
			{
				uint32 m = Bits(opcode, 0, 3), type = Bits(opcode, 5, 6), s = Bits(opcode, 8, 11);
				uint32 d = Bits(opcode, 12, 15), n = Bits(opcode, 16, 19), mode = Bits(opcode, 21, 24);
				uint32 rs = R((int)s) & 0xff;
				uint32 rn = R((int)n) + (n == 15 ? 4U : 0U);
				uint32 rm = R((int)m) + (m == 15 ? 4U : 0U);
				mCarry = mCpsr.c;

				Idle();
				switch (type)
				{
				case 0: rm = Lsl(rm, rs);
				case 1: rm = Lsr(rm, rs);
				case 2: rm = Asr(rm, rs);
				default: rm = Ror(rm, rs);
				}
				ArmALU(mode, d, rn, rm);
			}
		case .MemorySwap:
			{
				uint32 m = Bits(opcode, 0, 3), d = Bits(opcode, 12, 15), n = Bits(opcode, 16, 19);
				bool byte = BitSet(opcode, 22);
				Lock();
				uint32 word = Load32(byte ? Byte : Word, R((int)n));
				Store32(byte ? Byte : Word, R((int)n), R((int)m) + (m == 15 ? 4U : 0U));
				Unlock();
				Idle();
				SetR((int)d, word);
			}
		case .MoveHalfImmediate:
			{
				uint32 imm = Bits(opcode, 0, 3) | (Bits(opcode, 8, 11) << 4);
				ArmMoveHalf(opcode, imm);
			}
		case .MoveHalfRegister:
			ArmMoveHalf(opcode, R((int)Bits(opcode, 0, 3)));
		case .MoveImmediateOffset:
			ArmMoveOffset(opcode, Bits(opcode, 0, 11));
		case .MoveMultiple:
			ArmMoveMultiple(opcode);
		case .MoveRegisterOffset:
			{
				uint32 m = Bits(opcode, 0, 3), type = Bits(opcode, 5, 6), shift = Bits(opcode, 7, 11);
				uint32 rm = R((int)m);
				mCarry = mCpsr.c;
				rm = ShiftByType(type, rm, shift);
				ArmMoveOffset(opcode, rm);
			}
		case .MoveSignedImmediate:
			{
				uint32 imm = Bits(opcode, 0, 3) | (Bits(opcode, 8, 11) << 4);
				ArmMoveSigned(opcode, imm);
			}
		case .MoveSignedRegister:
			ArmMoveSigned(opcode, R((int)Bits(opcode, 0, 3)));
		case .MoveToRegisterFromRegister:
			SetR((int)Bits(opcode, 12, 15), R((int)Bits(opcode, 16, 19)));
		case .MoveToRegisterFromStatus:
			{
				uint32 d = Bits(opcode, 12, 15);
				bool mode = BitSet(opcode, 22);
				SetR((int)d, (mode && mCpsr.m != Psr.USR && mCpsr.m != Psr.SYS) ? Spsr().Value : mCpsr.Value);
			}
		case .MoveToStatusFromImmediate:
			{
				uint32 data = Bits(opcode, 0, 7), rotate = Bits(opcode, 8, 11), field = Bits(opcode, 16, 19);
				bool mode = BitSet(opcode, 22);
				if (rotate != 0) data = Ror(data, rotate << 1);
				ArmMoveToStatus(field, mode, data);
			}
		case .MoveToStatusFromRegister:
			{
				uint32 m = Bits(opcode, 0, 3), type = Bits(opcode, 5, 6), shift = Bits(opcode, 7, 11), field = Bits(opcode, 16, 19);
				bool mode = BitSet(opcode, 22);
				uint32 rm = R((int)m);
				mCarry = mCpsr.c;
				rm = ShiftByType(type, rm, shift);
				ArmMoveToStatus(field, mode, rm);
			}
		case .Multiply:
			{
				uint32 m = Bits(opcode, 0, 3), s = Bits(opcode, 8, 11), n = Bits(opcode, 12, 15), d = Bits(opcode, 16, 19);
				bool accumulate = BitSet(opcode, 21);
				if (accumulate) Idle();
				uint32 product = Mul(accumulate ? R((int)n) : 0, R((int)m), R((int)s));
				if (d != 15) SetR((int)d, product);
			}
		case .MultiplyLong:
			ArmMultiplyLong(opcode);
		case .SoftwareInterrupt:
			Exception(Psr.SVC, 0x08);
		case .Undefined, .Unbound:
			ArmUndefined();
		}
	}

	void ArmUndefined() { Exception(Psr.UND, 0x04); }

	void ArmMoveHalf(uint32 opcode, uint32 offset)
	{
		uint32 d = Bits(opcode, 12, 15), n = Bits(opcode, 16, 19);
		bool mode = BitSet(opcode, 20), writeback = BitSet(opcode, 21), up = BitSet(opcode, 23), pre = BitSet(opcode, 24);
		uint32 rn = R((int)n);
		uint32 rd = R((int)d) + (d == 15 ? 4U : 0U);

		if (pre) rn = up ? rn + offset : rn - offset;
		if (mode) rd = Load32(Half, rn);
		if (!mode) Store32(Half, rn, rd);
		if (!pre) rn = up ? rn + offset : rn - offset;

		if (!pre || writeback) SetR((int)n, rn + (n == 15 ? 4U : 0U));
		if (mode)
		{
			Idle();
			SetR((int)d, rd);
		}
	}

	void ArmMoveSigned(uint32 opcode, uint32 offset)
	{
		uint32 d = Bits(opcode, 12, 15), n = Bits(opcode, 16, 19);
		bool half = BitSet(opcode, 5), mode = BitSet(opcode, 20), writeback = BitSet(opcode, 21), up = BitSet(opcode, 23), pre = BitSet(opcode, 24);
		uint32 rn = R((int)n);
		uint32 rd = R((int)d) + (d == 15 ? 4U : 0U);

		if (pre) rn = up ? rn + offset : rn - offset;
		if (mode) rd = Load32((half ? Half : Byte) | Signed, rn);
		if (!mode) Store32((half ? Half : Byte) | Signed, rn, rd);
		if (!pre) rn = up ? rn + offset : rn - offset;

		if (!pre || writeback) SetR((int)n, rn + (n == 15 ? 4U : 0U));
		if (mode)
		{
			Idle();
			SetR((int)d, rd);
		}
	}

	// MoveImmediateOffset and MoveRegisterOffset share the same body (offset already computed)
	void ArmMoveOffset(uint32 opcode, uint32 offset)
	{
		uint32 d = Bits(opcode, 12, 15), n = Bits(opcode, 16, 19);
		bool mode = BitSet(opcode, 20), writeback = BitSet(opcode, 21), byte = BitSet(opcode, 22), up = BitSet(opcode, 23), pre = BitSet(opcode, 24);
		uint32 rn = R((int)n);
		uint32 rd = R((int)d) + (d == 15 ? 4U : 0U);

		if (pre) rn = up ? rn + offset : rn - offset;
		if (mode) rd = Load32(byte ? Byte : Word, rn);
		if (!mode) Store32(byte ? Byte : Word, rn, rd);
		if (!pre) rn = up ? rn + offset : rn - offset;

		if (!pre || writeback) SetR((int)n, rn);
		if (mode)
		{
			Idle();
			SetR((int)d, rd);
		}
	}

	static uint32 BitCount(uint32 v)
	{
		var v;
		uint32 c = 0;
		while (v != 0) { c += v & 1; v >>= 1; }
		return c;
	}

	void ArmMoveMultiple(uint32 opcode)
	{
		uint32 list = Bits(opcode, 0, 15), n = Bits(opcode, 16, 19);
		bool mode = BitSet(opcode, 20), writeback = BitSet(opcode, 21), type = BitSet(opcode, 22), up = BitSet(opcode, 23), pre = BitSet(opcode, 24);

		uint32 rn = R((int)n);
		uint32 bitCount = list != 0 ? BitCount(list) : 16;
		uint32 rnEnd = 0;
		if (up) rnEnd = R((int)n) + bitCount * 4;       // IA,IB
		if (!up) rnEnd = R((int)n) - bitCount * 4;      // DA,DB
		if (!pre && up) rn = rn + 0;                    // IA
		if (pre && up) rn = rn + 4;                     // IB
		if (pre && !up) rn = rn - bitCount * 4 + 0;     // DB
		if (!pre && !up) rn = rn - bitCount * 4 + 4;    // DA

		uint32 cpsrMode = mCpsr.m;
		bool usr = false;
		if (type && mode && !BitSet(list, 15)) usr = true;
		if (type && !mode) usr = true;
		if (usr) mCpsr.m = Psr.USR;

		if (writeback && mode && !BitSet(list, (int)n)) SetR((int)n, rnEnd);

		EndBurst();
		if (list == 0) list |= 1U << 15;
		for (int m < 16)
		{
			if (!BitSet(list, m)) continue;
			if (mode) SetR(m, Read(Word, rn));
			if (!mode)
			{
				Write(Word, rn, R(m) + (m == 15 ? 4U : 0U));
				if (writeback && n != 15) SetR((int)n, rnEnd); // writeback occurs after first access, but incrementing r15 supersedes this
			}
			rn += 4;
		}

		if (usr) mCpsr.m = cpsrMode;

		if (mode)
		{
			Idle();
			if (type && BitSet(list, 15) && mCpsr.m != Psr.USR && mCpsr.m != Psr.SYS)
				mCpsr.Assign(Spsr().Value);
		}
		else
		{
			EndBurst();
		}
	}

	void ArmMultiplyLong(uint32 opcode)
	{
		uint32 m = Bits(opcode, 0, 3), s = Bits(opcode, 8, 11), l = Bits(opcode, 12, 15), h = Bits(opcode, 16, 19);
		bool save = BitSet(opcode, 20), accumulate = BitSet(opcode, 21), sign = BitSet(opcode, 22);
		uint64 rm = R((int)m);
		uint64 rs = R((int)s);

		Idle();
		Idle();
		if (accumulate) Idle();

		if (sign)
		{
			if ((rs >> 8) != 0 && (rs >> 8) != 0xffffff) Idle();
			if ((rs >> 16) != 0 && (rs >> 16) != 0xffff) Idle();
			if ((rs >> 24) != 0 && (rs >> 24) != 0xff) Idle();
			rm = (uint64)(int64)(int32)(uint32)rm;
			rs = (uint64)(int64)(int32)(uint32)rs;
		}
		else
		{
			if ((rs >> 8) != 0) Idle();
			if ((rs >> 16) != 0) Idle();
			if ((rs >> 24) != 0) Idle();
		}

		uint64 rd = rm * rs;
		if (accumulate) rd += ((uint64)R((int)h) << 32) | ((uint64)R((int)l) << 0);

		if (l != 15) SetR((int)l, (uint32)(rd >> 0));
		if (h != 15) SetR((int)h, (uint32)(rd >> 32));

		if (save)
		{
			mCpsr.z = rd == 0;
			mCpsr.n = (rd >> 63) != 0;
		}
	}

	// ---- instructions-thumb.cpp ------------------------------------------------------------

	void ExecThumb(ThumbKind kind, uint32 op)
	{
		switch (kind)
		{
		case .ALU:
			{
				int d = (int)Bits(op, 0, 2), m = (int)Bits(op, 3, 5);
				uint32 mode = Bits(op, 6, 9);
				mCarry = mCpsr.c;
				switch (mode)
				{
				case 0: SetR(d, Bit(R(d) & R(m)));                          // AND
				case 1: SetR(d, Bit(R(d) ^ R(m)));                          // EOR
				case 2: SetR(d, Bit(Lsl(R(d), R(m)))); Idle();              // LSL
				case 3: SetR(d, Bit(Lsr(R(d), R(m)))); Idle();              // LSR
				case 4: SetR(d, Bit(Asr(R(d), R(m)))); Idle();              // ASR
				case 5: SetR(d, Add(R(d), R(m), mCpsr.c));                  // ADC
				case 6: SetR(d, Sub(R(d), R(m), mCpsr.c));                  // SBC
				case 7: SetR(d, Bit(Ror(R(d), R(m)))); Idle();              // ROR
				case 8: Bit(R(d) & R(m));                                   // TST
				case 9: SetR(d, Sub(0, R(m), true));                        // NEG
				case 10: Sub(R(d), R(m), true);                             // CMP
				case 11: Add(R(d), R(m), false);                            // CMN
				case 12: SetR(d, Bit(R(d) | R(m)));                         // ORR
				case 13: SetR(d, Mul(0, R(m), R(d)));                       // MUL
				case 14: SetR(d, Bit(R(d) & ~R(m)));                        // BIC
				default: SetR(d, Bit(~R(m)));                               // MVN
				}
			}
		case .ALUExtended:
			{
				int d = (int)(Bits(op, 0, 2) | (Bits(op, 7, 7) << 3));
				int m = (int)Bits(op, 3, 6);
				uint32 mode = Bits(op, 8, 9);
				switch (mode)
				{
				case 0: SetR(d, R(d) + R(m));        // ADD
				case 1: Sub(R(d), R(m), true);       // CMP
				case 2: SetR(d, R(m));               // MOV
				}
			}
		case .AddRegister:
			{
				uint32 imm = Bits(op, 0, 7);
				int d = (int)Bits(op, 8, 10);
				if (!BitSet(op, 11)) SetR(d, (R(15) & ~3U) + imm * 4);   // ADD pc
				else SetR(d, R(13) + imm * 4);                           // ADD sp
			}
		case .AdjustImmediate:
			{
				int d = (int)Bits(op, 0, 2), n = (int)Bits(op, 3, 5);
				uint32 imm = Bits(op, 6, 8);
				if (!BitSet(op, 9)) SetR(d, Add(R(n), imm, false));      // ADD
				else SetR(d, Sub(R(n), imm, true));                      // SUB
			}
		case .AdjustRegister:
			{
				int d = (int)Bits(op, 0, 2), n = (int)Bits(op, 3, 5), m = (int)Bits(op, 6, 8);
				if (!BitSet(op, 9)) SetR(d, Add(R(n), R(m), false));     // ADD
				else SetR(d, Sub(R(n), R(m), true));                     // SUB
			}
		case .AdjustStack:
			{
				uint32 imm = Bits(op, 0, 6);
				if (!BitSet(op, 7)) SetR(13, R(13) + imm * 4);           // ADD
				else SetR(13, R(13) - imm * 4);                          // SUB
			}
		case .BranchExchange:
			{
				uint32 address = R((int)Bits(op, 3, 6));
				mCpsr.t = (address & 1) != 0;
				SetR(15, address);
			}
		case .BranchFarPrefix:
			{
				int32 disp = (int32)(Bits(op, 0, 10) << 21) >> 21; // i11
				SetR(14, R(15) + (uint32)((disp * 2) << 11));
			}
		case .BranchFarSuffix:
			{
				uint32 disp = Bits(op, 0, 10);
				SetR(15, R(14) + disp * 2);
				SetR(14, mDecode.address | 1);
			}
		case .BranchNear:
			{
				int32 disp = (int32)(Bits(op, 0, 10) << 21) >> 21; // i11
				SetR(15, R(15) + (uint32)(disp * 2));
			}
		case .BranchTest:
			{
				int32 disp = (int32)(Bits(op, 0, 7) << 24) >> 24; // i8
				uint32 cond = Bits(op, 8, 11);
				if (!Tst(cond)) return;
				SetR(15, R(15) + (uint32)(disp * 2));
			}
		case .Immediate:
			{
				uint32 imm = Bits(op, 0, 7);
				int d = (int)Bits(op, 8, 10);
				uint32 mode = Bits(op, 11, 12);
				mCarry = mCpsr.c;
				switch (mode)
				{
				case 0: SetR(d, Bit(imm));                  // MOV
				case 1: Sub(R(d), imm, true);               // CMP
				case 2: SetR(d, Add(R(d), imm, false));     // ADD
				default: SetR(d, Sub(R(d), imm, true));     // SUB
				}
			}
		case .LoadLiteral:
			{
				uint32 disp = Bits(op, 0, 7);
				int d = (int)Bits(op, 8, 10);
				uint32 address = (R(15) & ~3U) + (disp << 2);
				SetR(d, Load32(Word, address));
				Idle();
			}
		case .MoveByteImmediate:
			{
				int d = (int)Bits(op, 0, 2), n = (int)Bits(op, 3, 5);
				uint32 offset = Bits(op, 6, 10);
				if (!BitSet(op, 11)) Store32(Byte, R(n) + offset, R(d));                 // STRB
				else { SetR(d, Load32(Byte, R(n) + offset)); Idle(); }                  // LDRB
			}
		case .MoveHalfImmediate:
			{
				int d = (int)Bits(op, 0, 2), n = (int)Bits(op, 3, 5);
				uint32 offset = Bits(op, 6, 10);
				if (!BitSet(op, 11)) Store32(Half, R(n) + offset * 2, R(d));             // STRH
				else { SetR(d, Load32(Half, R(n) + offset * 2)); Idle(); }              // LDRH
			}
		case .MoveMultiple:
			ThumbMoveMultiple(op);
		case .MoveRegisterOffset:
			{
				int d = (int)Bits(op, 0, 2), n = (int)Bits(op, 3, 5), m = (int)Bits(op, 6, 8);
				uint32 mode = Bits(op, 9, 11);
				switch (mode)
				{
				case 0: Store32(Word, R(n) + R(m), R(d));                                // STR
				case 1: Store32(Half, R(n) + R(m), R(d));                                // STRH
				case 2: Store32(Byte, R(n) + R(m), R(d));                                // STRB
				case 3: SetR(d, Load32(Byte | Signed, R(n) + R(m))); Idle();             // LDSB
				case 4: SetR(d, Load32(Word, R(n) + R(m))); Idle();                      // LDR
				case 5: SetR(d, Load32(Half, R(n) + R(m))); Idle();                      // LDRH
				case 6: SetR(d, Load32(Byte, R(n) + R(m))); Idle();                      // LDRB
				default: SetR(d, Load32(Half | Signed, R(n) + R(m))); Idle();            // LDSH
				}
			}
		case .MoveStack:
			{
				uint32 imm = Bits(op, 0, 7);
				int d = (int)Bits(op, 8, 10);
				if (!BitSet(op, 11)) Store32(Word, R(13) + imm * 4, R(d));               // STR
				else { SetR(d, Load32(Word, R(13) + imm * 4)); Idle(); }                // LDR
			}
		case .MoveWordImmediate:
			{
				int d = (int)Bits(op, 0, 2), n = (int)Bits(op, 3, 5);
				uint32 offset = Bits(op, 6, 10);
				if (!BitSet(op, 11)) Store32(Word, R(n) + offset * 4, R(d));             // STR
				else { SetR(d, Load32(Word, R(n) + offset * 4)); Idle(); }              // LDR
			}
		case .ShiftImmediate:
			{
				int d = (int)Bits(op, 0, 2), m = (int)Bits(op, 3, 5);
				uint32 imm = Bits(op, 6, 10);
				uint32 mode = Bits(op, 11, 12);
				switch (mode)
				{
				case 0: SetR(d, Bit(Lsl(R(m), imm)));                                    // LSL
				case 1: SetR(d, Bit(Lsr(R(m), imm != 0 ? imm : 32)));                   // LSR
				default: SetR(d, Bit(Asr(R(m), imm != 0 ? imm : 32)));                  // ASR
				}
			}
		case .SoftwareInterrupt:
			Exception(Psr.SVC, 0x08);
		case .StackMultiple:
			ThumbStackMultiple(op);
		case .Undefined, .Unbound:
			Exception(Psr.UND, 0x04);
		}
	}

	void ThumbMoveMultiple(uint32 op)
	{
		uint32 list = Bits(op, 0, 7);
		int n = (int)Bits(op, 8, 10);
		bool mode = BitSet(op, 11);

		uint32 rn = R(n);
		uint32 rlist = list;
		uint32 bitCount = rlist != 0 ? BitCount(rlist) : 16;
		uint32 rnEnd = R(n) + bitCount * 4;

		if (mode && !BitSet(rlist, n)) SetR(n, rnEnd);

		EndBurst();
		if (rlist == 0) rlist |= 1U << 15;
		for (int m < 16)
		{
			if (!BitSet(rlist, m)) continue;
			if (mode) SetR(m, Read(Word, rn)); // LDMIA
			if (!mode)
			{
				Write(Word, rn, R(m) + (m == 15 ? 2U : 0U)); // STMIA
				SetR(n, rnEnd); // writeback occurs after first access
			}
			rn += 4;
		}

		if (mode)
			Idle();
		else
			EndBurst();
	}

	void ThumbStackMultiple(uint32 op)
	{
		uint32 list = Bits(op, 0, 7);
		bool lrpc = BitSet(op, 8), mode = BitSet(op, 11);

		uint32 sp = R(13);
		uint32 rlist = list;
		if (lrpc)
		{
			if (mode) rlist |= 1U << 15; // POP
			if (!mode) rlist |= 1U << 14; // PUSH
		}
		uint32 bitCount = rlist != 0 ? BitCount(rlist) : 16;
		if (mode) SetR(13, R(13) + bitCount * 4);        // POP
		if (!mode) sp = sp - bitCount * 4 + 0;           // PUSH

		EndBurst();
		if (rlist == 0) rlist |= 1U << 15;
		for (int m < 16)
		{
			if (!BitSet(rlist, m)) continue;
			if (mode) SetR(m, Read(Word, sp));                                  // POP
			if (!mode) Write(Word, sp, R(m) + (m == 15 ? 2U : 0U));            // PUSH
			sp += 4;
		}

		if (mode)
		{
			Idle();
		}
		else
		{
			EndBurst();
			SetR(13, R(13) - bitCount * 4); // PUSH
		}
	}
}
