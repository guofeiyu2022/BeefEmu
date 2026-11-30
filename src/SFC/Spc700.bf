// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/component/processor/spc700 (Sony SPC700 core, used by the S-SMP).
using System;

namespace BeefEmu.SFC;

enum SOp : uint8 { ADC, AND, ASL, CMP, DEC, EOR, INC, LD, LSR, OR, ROL, ROR, SBC }
enum SOpW : uint8 { ADW, CPW, LDW, SBW }
enum Sr : uint8 { A, X, Y, S }

abstract class Spc700
{
	public abstract void Idle();
	public abstract uint8 Read(uint32 address);
	public abstract void Write(uint32 address, uint8 data);
	public abstract bool Synchronizing();

	// registers
	public uint32 PC;  // 16 bit
	public uint32 YA;  // 16 bit (A = low, Y = high)
	public uint32 X, S; // 8 bit
	public bool CF, ZF, IF, HF, BF, PF, VF, NF;
	public bool Wait, Stop;

	public uint32 RegA { [Inline] get => YA & 0xff; [Inline] set mut { YA = (YA & 0xff00) | (value & 0xff); } }
	public uint32 RegY { [Inline] get => (YA >> 8) & 0xff; [Inline] set mut { YA = (YA & 0x00ff) | ((value & 0xff) << 8); } }

	public uint32 GetP()
	{
		return (CF ? 1U : 0U) | (ZF ? 2U : 0U) | (IF ? 4U : 0U) | (HF ? 8U : 0U) | (BF ? 0x10U : 0U) | (PF ? 0x20U : 0U) | (VF ? 0x40U : 0U) | (NF ? 0x80U : 0U);
	}

	public void SetP(uint32 data)
	{
		CF = (data & 1) != 0; ZF = (data & 2) != 0; IF = (data & 4) != 0; HF = (data & 8) != 0;
		BF = (data & 0x10) != 0; PF = (data & 0x20) != 0; VF = (data & 0x40) != 0; NF = (data & 0x80) != 0;
	}

	public void PowerCore()
	{
		PC = 0;
		YA = 0;
		X = 0;
		S = 0xef;
		SetP(0x02);
		Wait = false;
		Stop = false;
	}

	uint32 GetR(Sr r)
	{
		switch (r)
		{
		case .A: return RegA;
		case .X: return X;
		case .Y: return RegY;
		case .S: return S;
		}
	}

	void SetR(Sr r, uint32 v)
	{
		switch (r)
		{
		case .A: RegA = v;
		case .X: X = v & 0xff;
		case .Y: RegY = v;
		case .S: S = v & 0xff;
		}
	}

	// ---- memory.cpp ----
	[Inline] uint32 Fetch()
	{
		let a = PC;
		PC = (PC + 1) & 0xffff;
		return Read(a);
	}

	[Inline] uint32 Load(uint32 address) => Read(((PF ? 0x100U : 0U) | (address & 0xff)));
	[Inline] void Store(uint32 address, uint32 data) { Write((PF ? 0x100U : 0U) | (address & 0xff), (uint8)data); }
	[Inline] uint32 Pull() { S = (S + 1) & 0xff; return Read(0x100 | S); }
	[Inline] void Push(uint32 data) { let s = S; S = (S - 1) & 0xff; Write(0x100 | s, (uint8)data); }

	// ---- algorithms.cpp ----
	uint32 AlgAdc(uint32 x, uint32 y)
	{
		int32 z = (int32)(x + y + (CF ? 1U : 0U));
		CF = z > 0xff;
		ZF = (z & 0xff) == 0;
		HF = (((uint32)x ^ y ^ (uint32)z) & 0x10) != 0;
		VF = ((~(x ^ y) & (x ^ (uint32)z)) & 0x80) != 0;
		NF = (z & 0x80) != 0;
		return (uint32)z & 0xff;
	}

	uint32 Alu(SOp op, uint32 x, uint32 y)
	{
		switch (op)
		{
		case .ADC: return AlgAdc(x, y);
		case .AND: { let r = x & y; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
		case .ASL: { CF = (x & 0x80) != 0; let r = (x << 1) & 0xff; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
		case .CMP: { int32 z = (int32)x - (int32)y; CF = z >= 0; ZF = (z & 0xff) == 0; NF = (z & 0x80) != 0; return x; }
		case .DEC: { let r = (uint32)(x - 1) & 0xff; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
		case .EOR: { let r = x ^ y; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
		case .INC: { let r = (x + 1) & 0xff; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
		case .LD: ZF = y == 0; NF = (y & 0x80) != 0; return y;
		case .LSR: { CF = (x & 1) != 0; let r = x >> 1; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
		case .OR: { let r = x | y; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
		case .ROL: { uint32 carry = CF ? 1U : 0U; CF = (x & 0x80) != 0; let r = ((x << 1) | carry) & 0xff; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
		case .ROR: { uint32 carry = CF ? 1U : 0U; CF = (x & 1) != 0; let r = (carry << 7) | (x >> 1); ZF = r == 0; NF = (r & 0x80) != 0; return r; }
		case .SBC: return AlgAdc(x, ~y & 0xff);
		}
	}

	uint32 AluW(SOpW op, uint32 x, uint32 y)
	{
		switch (op)
		{
		case .ADW:
			{
				CF = false;
				uint32 z = AlgAdc(x & 0xff, y & 0xff);
				z |= AlgAdc((x >> 8) & 0xff, (y >> 8) & 0xff) << 8;
				ZF = z == 0;
				return z;
			}
		case .CPW:
			{
				int32 z = (int32)x - (int32)y;
				CF = z >= 0; ZF = (z & 0xffff) == 0; NF = (z & 0x8000) != 0;
				return x;
			}
		case .LDW: ZF = y == 0; NF = (y & 0x8000) != 0; return y;
		case .SBW:
			{
				CF = true;
				uint32 z = AlgAdc(x & 0xff, ~y & 0xff); // SBC
				z |= AlgAdc((x >> 8) & 0xff, ~(y >> 8) & 0xff) << 8;
				ZF = z == 0;
				return z;
			}
		}
	}

	// ---- instructions.cpp ----
	void AbsoluteBitModify(int mode)
	{
		uint32 address = Fetch();
		address |= Fetch() << 8;
		int bit = (int)(address >> 13);
		address &= 0x1fff;
		uint32 data = Read(address);
		bool b = ((data >> bit) & 1) != 0;
		switch (mode)
		{
		case 0: Idle(); CF = CF || b; // or addr:bit
		case 1: Idle(); CF = CF || !b; // or !addr:bit
		case 2: CF = CF && b; // and addr:bit
		case 3: CF = CF && !b; // and !addr:bit
		case 4: Idle(); CF = CF != b; // eor addr:bit
		case 5: CF = b; // ld addr:bit
		case 6: // st addr:bit
			Idle();
			data = (data & ~(1U << bit)) | ((CF ? 1U : 0U) << bit);
			Write(address, (uint8)data);
		case 7: // not addr:bit
			data ^= 1U << bit;
			Write(address, (uint8)data);
		}
	}

	void AbsoluteBitSet(int bit, bool value)
	{
		uint32 address = Fetch();
		uint32 data = Load(address);
		data = (data & ~(1U << bit)) | ((value ? 1U : 0U) << bit);
		Store(address, data);
	}

	void AbsoluteRead(SOp op, Sr target)
	{
		uint32 address = Fetch();
		address |= Fetch() << 8;
		uint32 data = Read(address);
		SetR(target, Alu(op, GetR(target), data));
	}

	void AbsoluteModify(SOp op)
	{
		uint32 address = Fetch();
		address |= Fetch() << 8;
		uint32 data = Read(address);
		Write(address, (uint8)Alu(op, data, 0));
	}

	void AbsoluteWrite(Sr src)
	{
		uint32 address = Fetch();
		address |= Fetch() << 8;
		Read(address);
		Write(address, (uint8)GetR(src));
	}

	void AbsoluteIndexedRead(SOp op, Sr index)
	{
		uint32 address = Fetch();
		address |= Fetch() << 8;
		Idle();
		uint32 data = Read((address + GetR(index)) & 0xffff);
		RegA = Alu(op, RegA, data);
	}

	void AbsoluteIndexedWrite(Sr index)
	{
		uint32 address = Fetch();
		address |= Fetch() << 8;
		Idle();
		Read((address + GetR(index)) & 0xffff);
		Write((address + GetR(index)) & 0xffff, (uint8)RegA);
	}

	void Branch(bool take)
	{
		uint32 data = Fetch();
		if (!take) return;
		Idle();
		Idle();
		PC = (uint32)((int32)PC + (int32)(int8)data) & 0xffff;
	}

	void BranchBit(int bit, bool match)
	{
		uint32 address = Fetch();
		uint32 data = Load(address);
		Idle();
		uint32 displacement = Fetch();
		if ((((data >> bit) & 1) != 0) != match) return;
		Idle();
		Idle();
		PC = (uint32)((int32)PC + (int32)(int8)displacement) & 0xffff;
	}

	void BranchNotDirect()
	{
		uint32 address = Fetch();
		uint32 data = Load(address);
		Idle();
		uint32 displacement = Fetch();
		if (RegA == data) return;
		Idle();
		Idle();
		PC = (uint32)((int32)PC + (int32)(int8)displacement) & 0xffff;
	}

	void BranchNotDirectDecrement()
	{
		uint32 address = Fetch();
		uint32 data = Load(address);
		data = (data - 1) & 0xff;
		Store(address, data);
		uint32 displacement = Fetch();
		if (data == 0) return;
		Idle();
		Idle();
		PC = (uint32)((int32)PC + (int32)(int8)displacement) & 0xffff;
	}

	void BranchNotDirectIndexed(Sr index)
	{
		uint32 address = Fetch();
		Idle();
		uint32 data = Load(address + GetR(index));
		Idle();
		uint32 displacement = Fetch();
		if (RegA == data) return;
		Idle();
		Idle();
		PC = (uint32)((int32)PC + (int32)(int8)displacement) & 0xffff;
	}

	void BranchNotYDecrement()
	{
		Read(PC);
		Idle();
		uint32 displacement = Fetch();
		RegY = (RegY - 1) & 0xff;
		if (RegY == 0) return;
		Idle();
		Idle();
		PC = (uint32)((int32)PC + (int32)(int8)displacement) & 0xffff;
	}

	void Break()
	{
		Read(PC);
		Push(PC >> 8);
		Push(PC);
		Push(GetP());
		Idle();
		uint32 address = Read(0xffde + 0);
		address |= (uint32)Read(0xffde + 1) << 8;
		PC = address;
		IF = false;
		BF = true;
	}

	void CallAbsolute()
	{
		uint32 address = Fetch();
		address |= Fetch() << 8;
		Idle();
		Push(PC >> 8);
		Push(PC);
		Idle();
		Idle();
		PC = address;
	}

	void CallPage()
	{
		uint32 address = Fetch();
		Idle();
		Push(PC >> 8);
		Push(PC);
		Idle();
		PC = 0xff00 | address;
	}

	void CallTable(uint32 vector)
	{
		Read(PC);
		Idle();
		Push(PC >> 8);
		Push(PC);
		Idle();
		uint32 address = (0xffde - (vector << 1)) & 0xffff;
		uint32 pc = Read(address + 0);
		pc |= (uint32)Read((address + 1) & 0xffff) << 8;
		PC = pc;
	}

	void ComplementCarry()
	{
		Read(PC);
		Idle();
		CF = !CF;
	}

	void DecimalAdjustAdd()
	{
		Read(PC);
		Idle();
		if (CF || RegA > 0x99)
		{
			RegA = RegA + 0x60;
			CF = true;
		}
		if (HF || (RegA & 15) > 0x09)
		{
			RegA = RegA + 0x06;
		}
		ZF = RegA == 0;
		NF = (RegA & 0x80) != 0;
	}

	void DecimalAdjustSub()
	{
		Read(PC);
		Idle();
		if (!CF || RegA > 0x99)
		{
			RegA = RegA - 0x60;
			CF = false;
		}
		if (!HF || (RegA & 15) > 0x09)
		{
			RegA = RegA - 0x06;
		}
		ZF = RegA == 0;
		NF = (RegA & 0x80) != 0;
	}

	void DirectRead(SOp op, Sr target)
	{
		uint32 address = Fetch();
		uint32 data = Load(address);
		SetR(target, Alu(op, GetR(target), data));
	}

	void DirectModify(SOp op)
	{
		uint32 address = Fetch();
		uint32 data = Load(address);
		Store(address, Alu(op, data, 0));
	}

	void DirectWrite(Sr src)
	{
		uint32 address = Fetch();
		Load(address);
		Store(address, GetR(src));
	}

	void DirectDirectCompare(SOp op)
	{
		uint32 source = Fetch();
		uint32 rhs = Load(source);
		uint32 target = Fetch();
		uint32 lhs = Load(target);
		lhs = Alu(op, lhs, rhs);
		Idle();
	}

	void DirectDirectModify(SOp op)
	{
		uint32 source = Fetch();
		uint32 rhs = Load(source);
		uint32 target = Fetch();
		uint32 lhs = Load(target);
		lhs = Alu(op, lhs, rhs);
		Store(target, lhs);
	}

	void DirectDirectWrite()
	{
		uint32 source = Fetch();
		uint32 data = Load(source);
		uint32 target = Fetch();
		Store(target, data);
	}

	void DirectImmediateCompare(SOp op)
	{
		uint32 immediate = Fetch();
		uint32 address = Fetch();
		uint32 data = Load(address);
		data = Alu(op, data, immediate);
		Idle();
	}

	void DirectImmediateModify(SOp op)
	{
		uint32 immediate = Fetch();
		uint32 address = Fetch();
		uint32 data = Load(address);
		data = Alu(op, data, immediate);
		Store(address, data);
	}

	void DirectImmediateWrite()
	{
		uint32 immediate = Fetch();
		uint32 address = Fetch();
		Load(address);
		Store(address, immediate);
	}

	void DirectCompareWord(SOpW op)
	{
		uint32 address = Fetch();
		uint32 data = Load(address + 0);
		data |= Load(address + 1) << 8;
		YA = AluW(op, YA, data);
	}

	void DirectReadWord(SOpW op)
	{
		uint32 address = Fetch();
		uint32 data = Load(address + 0);
		Idle();
		data |= Load(address + 1) << 8;
		YA = AluW(op, YA, data);
	}

	void DirectModifyWord(int32 adjust)
	{
		uint32 address = Fetch();
		uint32 data = (uint32)((int32)Load(address + 0) + adjust) & 0xffff;
		Store(address + 0, data);
		data = (data + (Load(address + 1) << 8)) & 0xffff;
		Store(address + 1, data >> 8);
		ZF = data == 0;
		NF = (data & 0x8000) != 0;
	}

	void DirectWriteWord()
	{
		uint32 address = Fetch();
		Load(address + 0);
		Store(address + 0, RegA);
		Store(address + 1, RegY);
	}

	void DirectIndexedRead(SOp op, Sr target, Sr index)
	{
		uint32 address = Fetch();
		Idle();
		uint32 data = Load(address + GetR(index));
		SetR(target, Alu(op, GetR(target), data));
	}

	void DirectIndexedModify(SOp op, Sr index)
	{
		uint32 address = Fetch();
		Idle();
		uint32 data = Load(address + GetR(index));
		Store(address + GetR(index), Alu(op, data, 0));
	}

	void DirectIndexedWrite(Sr src, Sr index)
	{
		uint32 address = Fetch();
		Idle();
		Load(address + GetR(index));
		Store(address + GetR(index), GetR(src));
	}

	void Divide()
	{
		Read(PC);
		for (int i < 10) Idle();
		uint32 ya = YA;
		// overflow set if quotient >= 256
		HF = (RegY & 15) >= (X & 15);
		VF = RegY >= X;
		if (RegY < (X << 1))
		{
			// if quotient is <= 511 (will fit into 9-bit result)
			RegA = ya / X;
			RegY = ya % X;
		}
		else
		{
			// otherwise, the quotient won't fit into VF + A; this emulates the odd behavior of the S-SMP in this case
			RegA = 255 - (ya - (X << 9)) / (256 - X);
			RegY = X + (ya - (X << 9)) % (256 - X);
		}
		// result is set based on a (quotient) only
		ZF = RegA == 0;
		NF = (RegA & 0x80) != 0;
	}

	void ExchangeNibble()
	{
		Read(PC);
		Idle();
		Idle();
		Idle();
		RegA = (RegA >> 4) | (RegA << 4);
		ZF = RegA == 0;
		NF = (RegA & 0x80) != 0;
	}

	void FlagSet(int flag, bool value)
	{
		Read(PC);
		if (flag == 2) Idle(); // IF
		switch (flag)
		{
		case 0: CF = value;
		case 1: PF = value;
		case 2: IF = value;
		}
	}

	void ImmediateRead(SOp op, Sr target)
	{
		uint32 data = Fetch();
		SetR(target, Alu(op, GetR(target), data));
	}

	void ImpliedModify(SOp op, Sr target)
	{
		Read(PC);
		SetR(target, Alu(op, GetR(target), 0));
	}

	void IndexedIndirectRead(SOp op, Sr index)
	{
		uint32 indirect = Fetch();
		Idle();
		uint32 address = Load(indirect + GetR(index) + 0);
		address |= Load(indirect + GetR(index) + 1) << 8;
		uint32 data = Read(address);
		RegA = Alu(op, RegA, data);
	}

	void IndexedIndirectWrite(Sr src, Sr index)
	{
		uint32 indirect = Fetch();
		Idle();
		uint32 address = Load(indirect + GetR(index) + 0);
		address |= Load(indirect + GetR(index) + 1) << 8;
		Read(address);
		Write(address, (uint8)GetR(src));
	}

	void IndirectIndexedRead(SOp op, Sr index)
	{
		uint32 indirect = Fetch();
		Idle();
		uint32 address = Load(indirect + 0);
		address |= Load(indirect + 1) << 8;
		uint32 data = Read((address + GetR(index)) & 0xffff);
		RegA = Alu(op, RegA, data);
	}

	void IndirectIndexedWrite(Sr src, Sr index)
	{
		uint32 indirect = Fetch();
		uint32 address = Load(indirect + 0);
		address |= Load(indirect + 1) << 8;
		Idle();
		Read((address + GetR(index)) & 0xffff);
		Write((address + GetR(index)) & 0xffff, (uint8)GetR(src));
	}

	void IndirectXRead(SOp op)
	{
		Read(PC);
		uint32 data = Load(X);
		RegA = Alu(op, RegA, data);
	}

	void IndirectXWrite(Sr src)
	{
		Read(PC);
		Load(X);
		Store(X, GetR(src));
	}

	void IndirectXIncrementRead(Sr target)
	{
		Read(PC);
		let x = X;
		X = (X + 1) & 0xff;
		uint32 data = Load(x);
		SetR(target, data);
		Idle(); // quirk: consumes extra idle cycle compared to most read instructions
		ZF = data == 0;
		NF = (data & 0x80) != 0;
	}

	void IndirectXIncrementWrite(Sr src)
	{
		Read(PC);
		Idle(); // quirk: not a read cycle as with most write instructions
		let x = X;
		X = (X + 1) & 0xff;
		Store(x, GetR(src));
	}

	void IndirectXCompareIndirectY(SOp op)
	{
		Read(PC);
		uint32 rhs = Load(RegY);
		uint32 lhs = Load(X);
		lhs = Alu(op, lhs, rhs);
		Idle();
	}

	void IndirectXWriteIndirectY(SOp op)
	{
		Read(PC);
		uint32 rhs = Load(RegY);
		uint32 lhs = Load(X);
		lhs = Alu(op, lhs, rhs);
		Store(X, lhs);
	}

	void JumpAbsolute()
	{
		uint32 address = Fetch();
		address |= Fetch() << 8;
		PC = address;
	}

	void JumpIndirectX()
	{
		uint32 address = Fetch();
		address |= Fetch() << 8;
		Idle();
		uint32 pc = Read((address + X + 0) & 0xffff);
		pc |= (uint32)Read((address + X + 1) & 0xffff) << 8;
		PC = pc;
	}

	void Multiply()
	{
		Read(PC);
		for (int i < 7) Idle();
		uint32 ya = RegY * RegA;
		RegA = ya;
		RegY = ya >> 8;
		// result is set based on y (high-byte) only
		ZF = RegY == 0;
		NF = (RegY & 0x80) != 0;
	}

	void NoOperation() { Read(PC); }

	void OverflowClear()
	{
		Read(PC);
		HF = false;
		VF = false;
	}

	void PullReg(Sr target)
	{
		Read(PC);
		Idle();
		SetR(target, Pull());
	}

	void PullP()
	{
		Read(PC);
		Idle();
		SetP(Pull());
	}

	void PushVal(uint32 data)
	{
		Read(PC);
		Push(data);
		Idle();
	}

	void ReturnInterrupt()
	{
		Read(PC);
		Idle();
		SetP(Pull());
		uint32 address = Pull();
		address |= Pull() << 8;
		PC = address;
	}

	void ReturnSubroutine()
	{
		Read(PC);
		Idle();
		uint32 address = Pull();
		address |= Pull() << 8;
		PC = address;
	}

	public void InstructionStop()
	{
		Stop = true;
		while (Stop && !Synchronizing())
		{
			Read(PC);
			Idle();
		}
	}

	void TestSetBitsAbsolute(bool set)
	{
		uint32 address = Fetch();
		address |= Fetch() << 8;
		uint32 data = Read(address);
		uint32 z = (RegA - data) & 0xff;
		ZF = z == 0;
		NF = (z & 0x80) != 0;
		Read(address);
		Write(address, (uint8)(set ? (data | RegA) : (data & ~RegA)));
	}

	void Transfer(Sr from, Sr to)
	{
		Read(PC);
		SetR(to, GetR(from));
		if (to == .S) return;
		let v = GetR(to);
		ZF = v == 0;
		NF = (v & 0x80) != 0;
	}

	public void InstructionWait()
	{
		Wait = true;
		while (Wait && !Synchronizing())
		{
			Read(PC);
			Idle();
		}
	}

	// ---- instruction.cpp ----
	public void Instruction()
	{
		switch (Fetch())
		{
		case 0x00: NoOperation();
		case 0x01: CallTable(0);
		case 0x02: AbsoluteBitSet(0, true);
		case 0x03: BranchBit(0, true);
		case 0x04: DirectRead(.OR, .A);
		case 0x05: AbsoluteRead(.OR, .A);
		case 0x06: IndirectXRead(.OR);
		case 0x07: IndexedIndirectRead(.OR, .X);
		case 0x08: ImmediateRead(.OR, .A);
		case 0x09: DirectDirectModify(.OR);
		case 0x0a: AbsoluteBitModify(0);
		case 0x0b: DirectModify(.ASL);
		case 0x0c: AbsoluteModify(.ASL);
		case 0x0d: PushVal(GetP());
		case 0x0e: TestSetBitsAbsolute(true);
		case 0x0f: Break();
		case 0x10: Branch(!NF);
		case 0x11: CallTable(1);
		case 0x12: AbsoluteBitSet(0, false);
		case 0x13: BranchBit(0, false);
		case 0x14: DirectIndexedRead(.OR, .A, .X);
		case 0x15: AbsoluteIndexedRead(.OR, .X);
		case 0x16: AbsoluteIndexedRead(.OR, .Y);
		case 0x17: IndirectIndexedRead(.OR, .Y);
		case 0x18: DirectImmediateModify(.OR);
		case 0x19: IndirectXWriteIndirectY(.OR);
		case 0x1a: DirectModifyWord(-1);
		case 0x1b: DirectIndexedModify(.ASL, .X);
		case 0x1c: ImpliedModify(.ASL, .A);
		case 0x1d: ImpliedModify(.DEC, .X);
		case 0x1e: AbsoluteRead(.CMP, .X);
		case 0x1f: JumpIndirectX();
		case 0x20: FlagSet(1, false);
		case 0x21: CallTable(2);
		case 0x22: AbsoluteBitSet(1, true);
		case 0x23: BranchBit(1, true);
		case 0x24: DirectRead(.AND, .A);
		case 0x25: AbsoluteRead(.AND, .A);
		case 0x26: IndirectXRead(.AND);
		case 0x27: IndexedIndirectRead(.AND, .X);
		case 0x28: ImmediateRead(.AND, .A);
		case 0x29: DirectDirectModify(.AND);
		case 0x2a: AbsoluteBitModify(1);
		case 0x2b: DirectModify(.ROL);
		case 0x2c: AbsoluteModify(.ROL);
		case 0x2d: PushVal(RegA);
		case 0x2e: BranchNotDirect();
		case 0x2f: Branch(true);
		case 0x30: Branch(NF);
		case 0x31: CallTable(3);
		case 0x32: AbsoluteBitSet(1, false);
		case 0x33: BranchBit(1, false);
		case 0x34: DirectIndexedRead(.AND, .A, .X);
		case 0x35: AbsoluteIndexedRead(.AND, .X);
		case 0x36: AbsoluteIndexedRead(.AND, .Y);
		case 0x37: IndirectIndexedRead(.AND, .Y);
		case 0x38: DirectImmediateModify(.AND);
		case 0x39: IndirectXWriteIndirectY(.AND);
		case 0x3a: DirectModifyWord(1);
		case 0x3b: DirectIndexedModify(.ROL, .X);
		case 0x3c: ImpliedModify(.ROL, .A);
		case 0x3d: ImpliedModify(.INC, .X);
		case 0x3e: DirectRead(.CMP, .X);
		case 0x3f: CallAbsolute();
		case 0x40: FlagSet(1, true);
		case 0x41: CallTable(4);
		case 0x42: AbsoluteBitSet(2, true);
		case 0x43: BranchBit(2, true);
		case 0x44: DirectRead(.EOR, .A);
		case 0x45: AbsoluteRead(.EOR, .A);
		case 0x46: IndirectXRead(.EOR);
		case 0x47: IndexedIndirectRead(.EOR, .X);
		case 0x48: ImmediateRead(.EOR, .A);
		case 0x49: DirectDirectModify(.EOR);
		case 0x4a: AbsoluteBitModify(2);
		case 0x4b: DirectModify(.LSR);
		case 0x4c: AbsoluteModify(.LSR);
		case 0x4d: PushVal(X);
		case 0x4e: TestSetBitsAbsolute(false);
		case 0x4f: CallPage();
		case 0x50: Branch(!VF);
		case 0x51: CallTable(5);
		case 0x52: AbsoluteBitSet(2, false);
		case 0x53: BranchBit(2, false);
		case 0x54: DirectIndexedRead(.EOR, .A, .X);
		case 0x55: AbsoluteIndexedRead(.EOR, .X);
		case 0x56: AbsoluteIndexedRead(.EOR, .Y);
		case 0x57: IndirectIndexedRead(.EOR, .Y);
		case 0x58: DirectImmediateModify(.EOR);
		case 0x59: IndirectXWriteIndirectY(.EOR);
		case 0x5a: DirectCompareWord(.CPW);
		case 0x5b: DirectIndexedModify(.LSR, .X);
		case 0x5c: ImpliedModify(.LSR, .A);
		case 0x5d: Transfer(.A, .X);
		case 0x5e: AbsoluteRead(.CMP, .Y);
		case 0x5f: JumpAbsolute();
		case 0x60: FlagSet(0, false);
		case 0x61: CallTable(6);
		case 0x62: AbsoluteBitSet(3, true);
		case 0x63: BranchBit(3, true);
		case 0x64: DirectRead(.CMP, .A);
		case 0x65: AbsoluteRead(.CMP, .A);
		case 0x66: IndirectXRead(.CMP);
		case 0x67: IndexedIndirectRead(.CMP, .X);
		case 0x68: ImmediateRead(.CMP, .A);
		case 0x69: DirectDirectCompare(.CMP);
		case 0x6a: AbsoluteBitModify(3);
		case 0x6b: DirectModify(.ROR);
		case 0x6c: AbsoluteModify(.ROR);
		case 0x6d: PushVal(RegY);
		case 0x6e: BranchNotDirectDecrement();
		case 0x6f: ReturnSubroutine();
		case 0x70: Branch(VF);
		case 0x71: CallTable(7);
		case 0x72: AbsoluteBitSet(3, false);
		case 0x73: BranchBit(3, false);
		case 0x74: DirectIndexedRead(.CMP, .A, .X);
		case 0x75: AbsoluteIndexedRead(.CMP, .X);
		case 0x76: AbsoluteIndexedRead(.CMP, .Y);
		case 0x77: IndirectIndexedRead(.CMP, .Y);
		case 0x78: DirectImmediateCompare(.CMP);
		case 0x79: IndirectXCompareIndirectY(.CMP);
		case 0x7a: DirectReadWord(.ADW);
		case 0x7b: DirectIndexedModify(.ROR, .X);
		case 0x7c: ImpliedModify(.ROR, .A);
		case 0x7d: Transfer(.X, .A);
		case 0x7e: DirectRead(.CMP, .Y);
		case 0x7f: ReturnInterrupt();
		case 0x80: FlagSet(0, true);
		case 0x81: CallTable(8);
		case 0x82: AbsoluteBitSet(4, true);
		case 0x83: BranchBit(4, true);
		case 0x84: DirectRead(.ADC, .A);
		case 0x85: AbsoluteRead(.ADC, .A);
		case 0x86: IndirectXRead(.ADC);
		case 0x87: IndexedIndirectRead(.ADC, .X);
		case 0x88: ImmediateRead(.ADC, .A);
		case 0x89: DirectDirectModify(.ADC);
		case 0x8a: AbsoluteBitModify(4);
		case 0x8b: DirectModify(.DEC);
		case 0x8c: AbsoluteModify(.DEC);
		case 0x8d: ImmediateRead(.LD, .Y);
		case 0x8e: PullP();
		case 0x8f: DirectImmediateWrite();
		case 0x90: Branch(!CF);
		case 0x91: CallTable(9);
		case 0x92: AbsoluteBitSet(4, false);
		case 0x93: BranchBit(4, false);
		case 0x94: DirectIndexedRead(.ADC, .A, .X);
		case 0x95: AbsoluteIndexedRead(.ADC, .X);
		case 0x96: AbsoluteIndexedRead(.ADC, .Y);
		case 0x97: IndirectIndexedRead(.ADC, .Y);
		case 0x98: DirectImmediateModify(.ADC);
		case 0x99: IndirectXWriteIndirectY(.ADC);
		case 0x9a: DirectReadWord(.SBW);
		case 0x9b: DirectIndexedModify(.DEC, .X);
		case 0x9c: ImpliedModify(.DEC, .A);
		case 0x9d: Transfer(.S, .X);
		case 0x9e: Divide();
		case 0x9f: ExchangeNibble();
		case 0xa0: FlagSet(2, true);
		case 0xa1: CallTable(10);
		case 0xa2: AbsoluteBitSet(5, true);
		case 0xa3: BranchBit(5, true);
		case 0xa4: DirectRead(.SBC, .A);
		case 0xa5: AbsoluteRead(.SBC, .A);
		case 0xa6: IndirectXRead(.SBC);
		case 0xa7: IndexedIndirectRead(.SBC, .X);
		case 0xa8: ImmediateRead(.SBC, .A);
		case 0xa9: DirectDirectModify(.SBC);
		case 0xaa: AbsoluteBitModify(5);
		case 0xab: DirectModify(.INC);
		case 0xac: AbsoluteModify(.INC);
		case 0xad: ImmediateRead(.CMP, .Y);
		case 0xae: PullReg(.A);
		case 0xaf: IndirectXIncrementWrite(.A);
		case 0xb0: Branch(CF);
		case 0xb1: CallTable(11);
		case 0xb2: AbsoluteBitSet(5, false);
		case 0xb3: BranchBit(5, false);
		case 0xb4: DirectIndexedRead(.SBC, .A, .X);
		case 0xb5: AbsoluteIndexedRead(.SBC, .X);
		case 0xb6: AbsoluteIndexedRead(.SBC, .Y);
		case 0xb7: IndirectIndexedRead(.SBC, .Y);
		case 0xb8: DirectImmediateModify(.SBC);
		case 0xb9: IndirectXWriteIndirectY(.SBC);
		case 0xba: DirectReadWord(.LDW);
		case 0xbb: DirectIndexedModify(.INC, .X);
		case 0xbc: ImpliedModify(.INC, .A);
		case 0xbd: Transfer(.X, .S);
		case 0xbe: DecimalAdjustSub();
		case 0xbf: IndirectXIncrementRead(.A);
		case 0xc0: FlagSet(2, false);
		case 0xc1: CallTable(12);
		case 0xc2: AbsoluteBitSet(6, true);
		case 0xc3: BranchBit(6, true);
		case 0xc4: DirectWrite(.A);
		case 0xc5: AbsoluteWrite(.A);
		case 0xc6: IndirectXWrite(.A);
		case 0xc7: IndexedIndirectWrite(.A, .X);
		case 0xc8: ImmediateRead(.CMP, .X);
		case 0xc9: AbsoluteWrite(.X);
		case 0xca: AbsoluteBitModify(6);
		case 0xcb: DirectWrite(.Y);
		case 0xcc: AbsoluteWrite(.Y);
		case 0xcd: ImmediateRead(.LD, .X);
		case 0xce: PullReg(.X);
		case 0xcf: Multiply();
		case 0xd0: Branch(!ZF);
		case 0xd1: CallTable(13);
		case 0xd2: AbsoluteBitSet(6, false);
		case 0xd3: BranchBit(6, false);
		case 0xd4: DirectIndexedWrite(.A, .X);
		case 0xd5: AbsoluteIndexedWrite(.X);
		case 0xd6: AbsoluteIndexedWrite(.Y);
		case 0xd7: IndirectIndexedWrite(.A, .Y);
		case 0xd8: DirectWrite(.X);
		case 0xd9: DirectIndexedWrite(.X, .Y);
		case 0xda: DirectWriteWord();
		case 0xdb: DirectIndexedWrite(.Y, .X);
		case 0xdc: ImpliedModify(.DEC, .Y);
		case 0xdd: Transfer(.Y, .A);
		case 0xde: BranchNotDirectIndexed(.X);
		case 0xdf: DecimalAdjustAdd();
		case 0xe0: OverflowClear();
		case 0xe1: CallTable(14);
		case 0xe2: AbsoluteBitSet(7, true);
		case 0xe3: BranchBit(7, true);
		case 0xe4: DirectRead(.LD, .A);
		case 0xe5: AbsoluteRead(.LD, .A);
		case 0xe6: IndirectXRead(.LD);
		case 0xe7: IndexedIndirectRead(.LD, .X);
		case 0xe8: ImmediateRead(.LD, .A);
		case 0xe9: AbsoluteRead(.LD, .X);
		case 0xea: AbsoluteBitModify(7);
		case 0xeb: DirectRead(.LD, .Y);
		case 0xec: AbsoluteRead(.LD, .Y);
		case 0xed: ComplementCarry();
		case 0xee: PullReg(.Y);
		case 0xef: InstructionWait();
		case 0xf0: Branch(ZF);
		case 0xf1: CallTable(15);
		case 0xf2: AbsoluteBitSet(7, false);
		case 0xf3: BranchBit(7, false);
		case 0xf4: DirectIndexedRead(.LD, .A, .X);
		case 0xf5: AbsoluteIndexedRead(.LD, .X);
		case 0xf6: AbsoluteIndexedRead(.LD, .Y);
		case 0xf7: IndirectIndexedRead(.LD, .Y);
		case 0xf8: DirectRead(.LD, .X);
		case 0xf9: DirectIndexedRead(.LD, .X, .Y);
		case 0xfa: DirectDirectWrite();
		case 0xfb: DirectIndexedRead(.LD, .Y, .X);
		case 0xfc: ImpliedModify(.INC, .Y);
		case 0xfd: Transfer(.A, .Y);
		case 0xfe: BranchNotYDecrement();
		case 0xff: InstructionStop();
		}
	}
}
