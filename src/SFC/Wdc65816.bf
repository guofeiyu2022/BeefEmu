// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/component/processor/wdc65816 (WDC 65C816 core, used by the Ricoh 5A22).
// ares generates four instruction tables (M/X flag combinations) with macros; here the width is a runtime
// argument (`wide`) and the algorithms are selected with AluOp.
using System;

namespace BeefEmu.SFC;

struct R16
{
	public uint32 w;
	public uint32 L { [Inline] get => w & 0xff; [Inline] set mut { w = (w & 0xff00) | (value & 0xff); } }
	public uint32 H { [Inline] get => (w >> 8) & 0xff; [Inline] set mut { w = (w & 0x00ff) | ((value & 0xff) << 8); } }
	public uint32 W { [Inline] get => w; [Inline] set mut { w = value & 0xffff; } }
}

struct R24
{
	public uint32 d;
	public uint32 L { [Inline] get => d & 0xff; [Inline] set mut { d = (d & 0xffff00) | (value & 0xff); } }
	public uint32 H { [Inline] get => (d >> 8) & 0xff; [Inline] set mut { d = (d & 0xff00ff) | ((value & 0xff) << 8); } }
	public uint32 B { [Inline] get => (d >> 16) & 0xff; [Inline] set mut { d = (d & 0x00ffff) | ((value & 0xff) << 16); } }
	public uint32 W { [Inline] get => d & 0xffff; [Inline] set mut { d = (d & 0xff0000) | (value & 0xffff); } }
	public uint32 D { [Inline] get => d; [Inline] set mut { d = value & 0xffffff; } }
}

enum AluOp : uint8
{
	ADC, AND, ASL, BIT, CMP, CPX, CPY, DEC, EOR, INC, LDA, LDX, LDY, LSR, ORA, ROL, ROR, SBC, TRB, TSB
}

abstract class Wdc65816
{
	public abstract void Idle();
	public virtual void IdleBranch() {}
	public virtual void IdleJump() {}
	public abstract uint8 Read(uint32 address);
	public abstract void Write(uint32 address, uint8 data);
	public abstract void LastCycle();
	public abstract bool InterruptPending();
	public abstract bool Synchronizing();

	public bool Irq { get => mIrq; set { mIrq = value; } }

	// registers (Registers r)
	public R24 PC;
	public R16 A, X, Y, Z, S, D;
	public uint32 B; // 8 bit
	public bool CF, ZF, IF, DF, XF, MF, VF, NF;
	public bool EF; // emulation mode
	public bool mIrq; // IRQ pin
	public bool Wai;  // raised during wai, cleared after interrupt triggered
	public bool Stp;
	public uint32 Vector; // interrupt vector address (16 bit)
	public uint32 Mar;    // memory address register (24 bit)
	public uint32 Mdr;    // memory data register (8 bit)
	public R24 U, V, W;   // temporaries

	public uint32 GetP()
	{
		return (CF ? 1U : 0U) | (ZF ? 2U : 0U) | (IF ? 4U : 0U) | (DF ? 8U : 0U) | (XF ? 0x10U : 0U) | (MF ? 0x20U : 0U) | (VF ? 0x40U : 0U) | (NF ? 0x80U : 0U);
	}

	public void SetP(uint32 data)
	{
		CF = (data & 1) != 0;
		ZF = (data & 2) != 0;
		IF = (data & 4) != 0;
		DF = (data & 8) != 0;
		XF = (data & 0x10) != 0;
		MF = (data & 0x20) != 0;
		VF = (data & 0x40) != 0;
		NF = (data & 0x80) != 0;
	}

	public void PowerCore()
	{
		PC.d = 0;
		A.w = 0; X.w = 0; Y.w = 0;
		S.w = 0x01ff;
		D.w = 0;
		B = 0;
		SetP(0x34);
		EF = true;

		mIrq = false;
		Wai = false;
		Stp = false;
		Mar = 0;
		Mdr = 0;

		Vector = 0xfffc; // reset vector address
	}

	// ---- memory.cpp ----
	[Inline] void IdleIRQ()
	{
		if (InterruptPending())
		{
			// modify I/O cycle to bus read cycle, do not increment PC
			Read(PC.d);
		}
		else Idle();
	}

	[Inline] void Idle2() { if (D.L != 0) Idle(); }
	[Inline] void Idle4(uint32 x, uint32 y) { if (!XF || ((x & 0xffff) >> 8) != ((y & 0xffff) >> 8)) Idle(); }
	[Inline] void Idle6(uint32 address) { if (EF && PC.H != ((address & 0xffff) >> 8)) Idle(); }

	[Inline] uint8 Fetch()
	{
		uint32 pcw = PC.d & 0xffff;
		uint32 addr = (PC.B << 16) | pcw;
		PC.W = pcw + 1;
		return Read(addr);
	}

	uint8 Pull()
	{
		if (EF) S.L = S.L + 1; else S.W = S.w + 1;
		return Read(S.w);
	}

	void Push(uint32 data)
	{
		Write(S.w, (uint8)data);
		if (EF) S.L = S.L - 1; else S.W = S.w - 1;
	}

	uint8 PullN()
	{
		S.W = S.w + 1;
		return Read(S.w);
	}

	void PushN(uint32 data)
	{
		uint32 s = S.w;
		S.W = s - 1;
		Write(s, (uint8)data);
	}

	uint8 ReadDirect(uint32 address)
	{
		if (EF && D.L == 0) return Read(D.w | (address & 0xff));
		return Read((D.w + address) & 0xffff);
	}

	void WriteDirect(uint32 address, uint8 data)
	{
		if (EF && D.L == 0) { Write(D.w | (address & 0xff), data); return; }
		Write((D.w + address) & 0xffff, data);
	}

	uint8 ReadDirectX(uint32 address, uint32 offset)
	{
		// The (direct,X) addressing mode has a bug in which the high byte is wrapped within the page if E = 1 and D&0xFF != 0.
		if (EF && D.L != 0) return Read((((D.w + address) & 0xffff00) | ((D.w + address + offset) & 0xff)) & 0xffffff);
		return ReadDirect(address + offset);
	}

	uint8 ReadDirectN(uint32 address) => Read((D.w + address) & 0xffff);
	uint8 ReadBank(uint32 address) => Read(((B << 16) + address) & 0xffffff);
	void WriteBank(uint32 address, uint8 data) { Write(((B << 16) + address) & 0xffffff, data); }
	uint8 ReadStack(uint32 address) => Read((S.w + address) & 0xffff);
	void WriteStack(uint32 address, uint8 data) { Write((S.w + address) & 0xffff, data); }

	// ---- algorithms.cpp ----
	[Inline] void SetNZ(uint32 v, bool wide)
	{
		if (wide) { ZF = (v & 0xffff) == 0; NF = (v & 0x8000) != 0; }
		else { ZF = (v & 0xff) == 0; NF = (v & 0x80) != 0; }
	}

	uint32 Alu(AluOp op, bool wide, uint32 data)
	{
		if (!wide)
		{
			switch (op)
			{
			case .ADC:
				{
					int32 result;
					if (!DF) result = (int32)(A.L + data + (CF ? 1U : 0U));
					else
					{
						result = (int32)((A.L & 0x0f) + (data & 0x0f) + (CF ? 1U : 0U));
						if (result > 0x09) result += 0x06;
						CF = result > 0x0f;
						result = (int32)((A.L & 0xf0) + (data & 0xf0) + (CF ? 0x10U : 0U) + ((uint32)result & 0x0f));
					}
					VF = ((~(A.L ^ data) & (A.L ^ (uint32)result)) & 0x80) != 0;
					if (DF && result > 0x9f) result += 0x60;
					CF = result > 0xff;
					ZF = (result & 0xff) == 0;
					NF = (result & 0x80) != 0;
					A.L = (uint32)result;
					return A.L;
				}
			case .AND: A.L = A.L & data; ZF = A.L == 0; NF = (A.L & 0x80) != 0; return A.L;
			case .ASL:
				{
					CF = (data & 0x80) != 0;
					let r = (data << 1) & 0xff;
					ZF = r == 0; NF = (r & 0x80) != 0;
					return r;
				}
			case .BIT: ZF = (data & A.L) == 0; VF = (data & 0x40) != 0; NF = (data & 0x80) != 0; return data;
			case .CMP:
				{
					int32 result = (int32)A.L - (int32)data;
					CF = result >= 0; ZF = (result & 0xff) == 0; NF = (result & 0x80) != 0;
					return (uint32)result & 0xff;
				}
			case .CPX:
				{
					int32 result = (int32)X.L - (int32)data;
					CF = result >= 0; ZF = (result & 0xff) == 0; NF = (result & 0x80) != 0;
					return (uint32)result & 0xff;
				}
			case .CPY:
				{
					int32 result = (int32)Y.L - (int32)data;
					CF = result >= 0; ZF = (result & 0xff) == 0; NF = (result & 0x80) != 0;
					return (uint32)result & 0xff;
				}
			case .DEC: { let r = (uint32)(data - 1) & 0xff; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
			case .EOR: A.L = A.L ^ data; ZF = A.L == 0; NF = (A.L & 0x80) != 0; return A.L;
			case .INC: { let r = (data + 1) & 0xff; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
			case .LDA: A.L = data; ZF = A.L == 0; NF = (A.L & 0x80) != 0; return data;
			case .LDX: X.L = data; ZF = X.L == 0; NF = (X.L & 0x80) != 0; return data;
			case .LDY: Y.L = data; ZF = Y.L == 0; NF = (Y.L & 0x80) != 0; return data;
			case .LSR: { CF = (data & 1) != 0; let r = data >> 1; ZF = r == 0; NF = (r & 0x80) != 0; return r; }
			case .ORA: A.L = A.L | data; ZF = A.L == 0; NF = (A.L & 0x80) != 0; return A.L;
			case .ROL:
				{
					uint32 carry = CF ? 1U : 0U;
					CF = (data & 0x80) != 0;
					let r = ((data << 1) | carry) & 0xff;
					ZF = r == 0; NF = (r & 0x80) != 0;
					return r;
				}
			case .ROR:
				{
					uint32 carry = CF ? 1U : 0U;
					CF = (data & 1) != 0;
					let r = (carry << 7) | (data >> 1);
					ZF = r == 0; NF = (r & 0x80) != 0;
					return r;
				}
			case .SBC:
				{
					int32 result;
					var data;
					data = ~data & 0xff;
					if (!DF) result = (int32)(A.L + data + (CF ? 1U : 0U));
					else
					{
						result = (int32)((A.L & 0x0f) + (data & 0x0f) + (CF ? 1U : 0U));
						if (result <= 0x0f) result -= 0x06;
						CF = result > 0x0f;
						result = (int32)((A.L & 0xf0) + (data & 0xf0) + (CF ? 0x10U : 0U) + ((uint32)result & 0x0f));
					}
					VF = ((~(A.L ^ data) & (A.L ^ (uint32)result)) & 0x80) != 0;
					if (DF && result <= 0xff) result -= 0x60;
					CF = result > 0xff;
					ZF = (result & 0xff) == 0;
					NF = (result & 0x80) != 0;
					A.L = (uint32)result;
					return A.L;
				}
			case .TRB: ZF = (data & A.L) == 0; return data & ~A.L & 0xff;
			case .TSB: ZF = (data & A.L) == 0; return (data | A.L) & 0xff;
			}
		}
		else
		{
			switch (op)
			{
			case .ADC:
				{
					int32 result;
					if (!DF) result = (int32)(A.w + data + (CF ? 1U : 0U));
					else
					{
						result = (int32)((A.w & 0x000f) + (data & 0x000f) + (CF ? 1U : 0U));
						if (result > 0x0009) result += 0x0006;
						CF = result > 0x000f;
						result = (int32)((A.w & 0x00f0) + (data & 0x00f0) + (CF ? 0x10U : 0U) + ((uint32)result & 0x000f));
						if (result > 0x009f) result += 0x0060;
						CF = result > 0x00ff;
						result = (int32)((A.w & 0x0f00) + (data & 0x0f00) + (CF ? 0x100U : 0U) + ((uint32)result & 0x00ff));
						if (result > 0x09ff) result += 0x0600;
						CF = result > 0x0fff;
						result = (int32)((A.w & 0xf000) + (data & 0xf000) + (CF ? 0x1000U : 0U) + ((uint32)result & 0x0fff));
					}
					VF = ((~(A.w ^ data) & (A.w ^ (uint32)result)) & 0x8000) != 0;
					if (DF && result > 0x9fff) result += 0x6000;
					CF = result > 0xffff;
					ZF = (result & 0xffff) == 0;
					NF = (result & 0x8000) != 0;
					A.W = (uint32)result;
					return A.w;
				}
			case .AND: A.W = A.w & data; ZF = A.w == 0; NF = (A.w & 0x8000) != 0; return A.w;
			case .ASL:
				{
					CF = (data & 0x8000) != 0;
					let r = (data << 1) & 0xffff;
					ZF = r == 0; NF = (r & 0x8000) != 0;
					return r;
				}
			case .BIT: ZF = (data & A.w) == 0; VF = (data & 0x4000) != 0; NF = (data & 0x8000) != 0; return data;
			case .CMP:
				{
					int32 result = (int32)A.w - (int32)data;
					CF = result >= 0; ZF = (result & 0xffff) == 0; NF = (result & 0x8000) != 0;
					return (uint32)result & 0xffff;
				}
			case .CPX:
				{
					int32 result = (int32)X.w - (int32)data;
					CF = result >= 0; ZF = (result & 0xffff) == 0; NF = (result & 0x8000) != 0;
					return (uint32)result & 0xffff;
				}
			case .CPY:
				{
					int32 result = (int32)Y.w - (int32)data;
					CF = result >= 0; ZF = (result & 0xffff) == 0; NF = (result & 0x8000) != 0;
					return (uint32)result & 0xffff;
				}
			case .DEC: { let r = (uint32)(data - 1) & 0xffff; ZF = r == 0; NF = (r & 0x8000) != 0; return r; }
			case .EOR: A.W = A.w ^ data; ZF = A.w == 0; NF = (A.w & 0x8000) != 0; return A.w;
			case .INC: { let r = (data + 1) & 0xffff; ZF = r == 0; NF = (r & 0x8000) != 0; return r; }
			case .LDA: A.W = data; ZF = A.w == 0; NF = (A.w & 0x8000) != 0; return data;
			case .LDX: X.W = data; ZF = X.w == 0; NF = (X.w & 0x8000) != 0; return data;
			case .LDY: Y.W = data; ZF = Y.w == 0; NF = (Y.w & 0x8000) != 0; return data;
			case .LSR: { CF = (data & 1) != 0; let r = data >> 1; ZF = r == 0; NF = (r & 0x8000) != 0; return r; }
			case .ORA: A.W = A.w | data; ZF = A.w == 0; NF = (A.w & 0x8000) != 0; return A.w;
			case .ROL:
				{
					uint32 carry = CF ? 1U : 0U;
					CF = (data & 0x8000) != 0;
					let r = ((data << 1) | carry) & 0xffff;
					ZF = r == 0; NF = (r & 0x8000) != 0;
					return r;
				}
			case .ROR:
				{
					uint32 carry = CF ? 1U : 0U;
					CF = (data & 1) != 0;
					let r = (carry << 15) | (data >> 1);
					ZF = r == 0; NF = (r & 0x8000) != 0;
					return r;
				}
			case .SBC:
				{
					int32 result;
					var data;
					data = ~data & 0xffff;
					if (!DF) result = (int32)(A.w + data + (CF ? 1U : 0U));
					else
					{
						result = (int32)((A.w & 0x000f) + (data & 0x000f) + (CF ? 1U : 0U));
						if (result <= 0x000f) result -= 0x0006;
						CF = result > 0x000f;
						result = (int32)((A.w & 0x00f0) + (data & 0x00f0) + (CF ? 0x10U : 0U) + ((uint32)result & 0x000f));
						if (result <= 0x00ff) result -= 0x0060;
						CF = result > 0x00ff;
						result = (int32)((A.w & 0x0f00) + (data & 0x0f00) + (CF ? 0x100U : 0U) + ((uint32)result & 0x00ff));
						if (result <= 0x0fff) result -= 0x0600;
						CF = result > 0x0fff;
						result = (int32)((A.w & 0xf000) + (data & 0xf000) + (CF ? 0x1000U : 0U) + ((uint32)result & 0x0fff));
					}
					VF = ((~(A.w ^ data) & (A.w ^ (uint32)result)) & 0x8000) != 0;
					if (DF && result <= 0xffff) result -= 0x6000;
					CF = result > 0xffff;
					ZF = (result & 0xffff) == 0;
					NF = (result & 0x8000) != 0;
					A.W = (uint32)result;
					return A.w;
				}
			case .TRB: ZF = (data & A.w) == 0; return data & ~A.w & 0xffff;
			case .TSB: ZF = (data & A.w) == 0; return (data | A.w) & 0xffff;
			}
		}
	}

	// ---- instructions-read.cpp ----
	void ImmediateRead(AluOp op, bool wide)
	{
		if (!wide)
		{
			LastCycle(); W.L = Fetch();
			Alu(op, false, W.L);
		}
		else
		{
			W.L = Fetch();
			LastCycle(); W.H = Fetch();
			Alu(op, true, W.W);
		}
	}

	void BankRead(AluOp op, bool wide)
	{
		V.L = Fetch();
		V.H = Fetch();
		if (!wide)
		{
			LastCycle(); W.L = ReadBank(V.W + 0);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = ReadBank(V.W + 0);
			LastCycle(); W.H = ReadBank(V.W + 1);
			Alu(op, true, W.W);
		}
	}

	void BankReadI(AluOp op, bool wide, uint32 I)
	{
		V.L = Fetch();
		V.H = Fetch();
		Idle4(V.W, V.W + I);
		if (!wide)
		{
			LastCycle(); W.L = ReadBank(V.W + I + 0);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = ReadBank(V.W + I + 0);
			LastCycle(); W.H = ReadBank(V.W + I + 1);
			Alu(op, true, W.W);
		}
	}

	void LongRead(AluOp op, bool wide, uint32 I = 0)
	{
		V.L = Fetch();
		V.H = Fetch();
		V.B = Fetch();
		if (!wide)
		{
			LastCycle(); W.L = Read((V.D + I + 0) & 0xffffff);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = Read((V.D + I + 0) & 0xffffff);
			LastCycle(); W.H = Read((V.D + I + 1) & 0xffffff);
			Alu(op, true, W.W);
		}
	}

	void DirectRead(AluOp op, bool wide)
	{
		U.L = Fetch();
		Idle2();
		if (!wide)
		{
			LastCycle(); W.L = ReadDirect(U.L + 0);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = ReadDirect(U.L + 0);
			LastCycle(); W.H = ReadDirect(U.L + 1);
			Alu(op, true, W.W);
		}
	}

	void DirectReadI(AluOp op, bool wide, uint32 I)
	{
		U.L = Fetch();
		Idle2();
		Idle();
		if (!wide)
		{
			LastCycle(); W.L = ReadDirect(U.L + I + 0);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = ReadDirect(U.L + I + 0);
			LastCycle(); W.H = ReadDirect(U.L + I + 1);
			Alu(op, true, W.W);
		}
	}

	void IndirectRead(AluOp op, bool wide)
	{
		U.L = Fetch();
		Idle2();
		V.L = ReadDirect(U.L + 0);
		V.H = ReadDirect(U.L + 1);
		if (!wide)
		{
			LastCycle(); W.L = ReadBank(V.W + 0);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = ReadBank(V.W + 0);
			LastCycle(); W.H = ReadBank(V.W + 1);
			Alu(op, true, W.W);
		}
	}

	void IndexedIndirectRead(AluOp op, bool wide)
	{
		U.L = Fetch();
		Idle2();
		Idle();
		V.L = ReadDirectX(U.L + X.w, 0);
		V.H = ReadDirectX(U.L + X.w, 1);
		if (!wide)
		{
			LastCycle(); W.L = ReadBank(V.W + 0);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = ReadBank(V.W + 0);
			LastCycle(); W.H = ReadBank(V.W + 1);
			Alu(op, true, W.W);
		}
	}

	void IndirectIndexedRead(AluOp op, bool wide)
	{
		U.L = Fetch();
		Idle2();
		V.L = ReadDirect(U.L + 0);
		V.H = ReadDirect(U.L + 1);
		Idle4(V.W, V.W + Y.w);
		if (!wide)
		{
			LastCycle(); W.L = ReadBank(V.W + Y.w + 0);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = ReadBank(V.W + Y.w + 0);
			LastCycle(); W.H = ReadBank(V.W + Y.w + 1);
			Alu(op, true, W.W);
		}
	}

	void IndirectLongRead(AluOp op, bool wide, uint32 I = 0)
	{
		U.L = Fetch();
		Idle2();
		V.L = ReadDirectN(U.L + 0);
		V.H = ReadDirectN(U.L + 1);
		V.B = ReadDirectN(U.L + 2);
		if (!wide)
		{
			LastCycle(); W.L = Read((V.D + I + 0) & 0xffffff);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = Read((V.D + I + 0) & 0xffffff);
			LastCycle(); W.H = Read((V.D + I + 1) & 0xffffff);
			Alu(op, true, W.W);
		}
	}

	void StackRead(AluOp op, bool wide)
	{
		U.L = Fetch();
		Idle();
		if (!wide)
		{
			LastCycle(); W.L = ReadStack(U.L + 0);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = ReadStack(U.L + 0);
			LastCycle(); W.H = ReadStack(U.L + 1);
			Alu(op, true, W.W);
		}
	}

	void IndirectStackRead(AluOp op, bool wide)
	{
		U.L = Fetch();
		Idle();
		V.L = ReadStack(U.L + 0);
		V.H = ReadStack(U.L + 1);
		Idle();
		if (!wide)
		{
			LastCycle(); W.L = ReadBank(V.W + Y.w + 0);
			Alu(op, false, W.L);
		}
		else
		{
			W.L = ReadBank(V.W + Y.w + 0);
			LastCycle(); W.H = ReadBank(V.W + Y.w + 1);
			Alu(op, true, W.W);
		}
	}

	// ---- instructions-write.cpp ----
	void BankWrite(bool wide, uint32 F)
	{
		V.L = Fetch();
		V.H = Fetch();
		if (!wide) { LastCycle(); WriteBank(V.W + 0, (uint8)(F & 0xff)); }
		else
		{
			WriteBank(V.W + 0, (uint8)(F & 0xff));
			LastCycle(); WriteBank(V.W + 1, (uint8)((F >> 8) & 0xff));
		}
	}

	void BankWriteI(bool wide, uint32 F, uint32 I)
	{
		V.L = Fetch();
		V.H = Fetch();
		Idle();
		if (!wide) { LastCycle(); WriteBank(V.W + I + 0, (uint8)(F & 0xff)); }
		else
		{
			WriteBank(V.W + I + 0, (uint8)(F & 0xff));
			LastCycle(); WriteBank(V.W + I + 1, (uint8)((F >> 8) & 0xff));
		}
	}

	void LongWrite(bool wide, uint32 I = 0)
	{
		V.L = Fetch();
		V.H = Fetch();
		V.B = Fetch();
		if (!wide) { LastCycle(); Write((V.D + I + 0) & 0xffffff, (uint8)A.L); }
		else
		{
			Write((V.D + I + 0) & 0xffffff, (uint8)A.L);
			LastCycle(); Write((V.D + I + 1) & 0xffffff, (uint8)A.H);
		}
	}

	void DirectWrite(bool wide, uint32 F)
	{
		U.L = Fetch();
		Idle2();
		if (!wide) { LastCycle(); WriteDirect(U.L + 0, (uint8)(F & 0xff)); }
		else
		{
			WriteDirect(U.L + 0, (uint8)(F & 0xff));
			LastCycle(); WriteDirect(U.L + 1, (uint8)((F >> 8) & 0xff));
		}
	}

	void DirectWriteI(bool wide, uint32 F, uint32 I)
	{
		U.L = Fetch();
		Idle2();
		Idle();
		if (!wide) { LastCycle(); WriteDirect(U.L + I + 0, (uint8)(F & 0xff)); }
		else
		{
			WriteDirect(U.L + I + 0, (uint8)(F & 0xff));
			LastCycle(); WriteDirect(U.L + I + 1, (uint8)((F >> 8) & 0xff));
		}
	}

	void IndirectWrite(bool wide)
	{
		U.L = Fetch();
		Idle2();
		V.L = ReadDirect(U.L + 0);
		V.H = ReadDirect(U.L + 1);
		if (!wide) { LastCycle(); WriteBank(V.W + 0, (uint8)A.L); }
		else
		{
			WriteBank(V.W + 0, (uint8)A.L);
			LastCycle(); WriteBank(V.W + 1, (uint8)A.H);
		}
	}

	void IndexedIndirectWrite(bool wide)
	{
		U.L = Fetch();
		Idle2();
		Idle();
		V.L = ReadDirectX(U.L + X.w, 0);
		V.H = ReadDirectX(U.L + X.w, 1);
		if (!wide) { LastCycle(); WriteBank(V.W + 0, (uint8)A.L); }
		else
		{
			WriteBank(V.W + 0, (uint8)A.L);
			LastCycle(); WriteBank(V.W + 1, (uint8)A.H);
		}
	}

	void IndirectIndexedWrite(bool wide)
	{
		U.L = Fetch();
		Idle2();
		V.L = ReadDirect(U.L + 0);
		V.H = ReadDirect(U.L + 1);
		Idle();
		if (!wide) { LastCycle(); WriteBank(V.W + Y.w + 0, (uint8)A.L); }
		else
		{
			WriteBank(V.W + Y.w + 0, (uint8)A.L);
			LastCycle(); WriteBank(V.W + Y.w + 1, (uint8)A.H);
		}
	}

	void IndirectLongWrite(bool wide, uint32 I = 0)
	{
		U.L = Fetch();
		Idle2();
		V.L = ReadDirectN(U.L + 0);
		V.H = ReadDirectN(U.L + 1);
		V.B = ReadDirectN(U.L + 2);
		if (!wide) { LastCycle(); Write((V.D + I + 0) & 0xffffff, (uint8)A.L); }
		else
		{
			Write((V.D + I + 0) & 0xffffff, (uint8)A.L);
			LastCycle(); Write((V.D + I + 1) & 0xffffff, (uint8)A.H);
		}
	}

	void StackWrite(bool wide)
	{
		U.L = Fetch();
		Idle();
		if (!wide) { LastCycle(); WriteStack(U.L + 0, (uint8)A.L); }
		else
		{
			WriteStack(U.L + 0, (uint8)A.L);
			LastCycle(); WriteStack(U.L + 1, (uint8)A.H);
		}
	}

	void IndirectStackWrite(bool wide)
	{
		U.L = Fetch();
		Idle();
		V.L = ReadStack(U.L + 0);
		V.H = ReadStack(U.L + 1);
		Idle();
		if (!wide) { LastCycle(); WriteBank(V.W + Y.w + 0, (uint8)A.L); }
		else
		{
			WriteBank(V.W + Y.w + 0, (uint8)A.L);
			LastCycle(); WriteBank(V.W + Y.w + 1, (uint8)A.H);
		}
	}

	// ---- instructions-modify.cpp ----
	void ImpliedModify(AluOp op, bool wide, ref R16 M)
	{
		LastCycle(); IdleIRQ();
		if (!wide) M.L = Alu(op, false, M.L);
		else M.W = Alu(op, true, M.w);
	}

	void BankModify(AluOp op, bool wide)
	{
		V.L = Fetch();
		V.H = Fetch();
		if (!wide)
		{
			W.L = ReadBank(V.W + 0);
			Idle();
			W.L = Alu(op, false, W.L);
			LastCycle(); WriteBank(V.W + 0, (uint8)W.L);
		}
		else
		{
			W.L = ReadBank(V.W + 0);
			W.H = ReadBank(V.W + 1);
			Idle();
			W.W = Alu(op, true, W.W);
			WriteBank(V.W + 1, (uint8)W.H);
			LastCycle(); WriteBank(V.W + 0, (uint8)W.L);
		}
	}

	void BankIndexedModify(AluOp op, bool wide)
	{
		V.L = Fetch();
		V.H = Fetch();
		Idle();
		if (!wide)
		{
			W.L = ReadBank(V.W + X.w + 0);
			Idle();
			W.L = Alu(op, false, W.L);
			LastCycle(); WriteBank(V.W + X.w + 0, (uint8)W.L);
		}
		else
		{
			W.L = ReadBank(V.W + X.w + 0);
			W.H = ReadBank(V.W + X.w + 1);
			Idle();
			W.W = Alu(op, true, W.W);
			WriteBank(V.W + X.w + 1, (uint8)W.H);
			LastCycle(); WriteBank(V.W + X.w + 0, (uint8)W.L);
		}
	}

	void DirectModify(AluOp op, bool wide)
	{
		U.L = Fetch();
		Idle2();
		if (!wide)
		{
			W.L = ReadDirect(U.L + 0);
			Idle();
			W.L = Alu(op, false, W.L);
			LastCycle(); WriteDirect(U.L + 0, (uint8)W.L);
		}
		else
		{
			W.L = ReadDirect(U.L + 0);
			W.H = ReadDirect(U.L + 1);
			Idle();
			W.W = Alu(op, true, W.W);
			WriteDirect(U.L + 1, (uint8)W.H);
			LastCycle(); WriteDirect(U.L + 0, (uint8)W.L);
		}
	}

	void DirectIndexedModify(AluOp op, bool wide)
	{
		U.L = Fetch();
		Idle2();
		Idle();
		if (!wide)
		{
			W.L = ReadDirect(U.L + X.w + 0);
			Idle();
			W.L = Alu(op, false, W.L);
			LastCycle(); WriteDirect(U.L + X.w + 0, (uint8)W.L);
		}
		else
		{
			W.L = ReadDirect(U.L + X.w + 0);
			W.H = ReadDirect(U.L + X.w + 1);
			Idle();
			W.W = Alu(op, true, W.W);
			WriteDirect(U.L + X.w + 1, (uint8)W.H);
			LastCycle(); WriteDirect(U.L + X.w + 0, (uint8)W.L);
		}
	}

	// ---- instructions-pc.cpp ----
	void Branch(bool take)
	{
		if (!take)
		{
			LastCycle(); Fetch();
		}
		else
		{
			U.L = Fetch();
			V.W = (uint32)((int32)PC.d + (int32)(int8)U.L);
			Idle6(V.W);
			LastCycle(); Idle();
			PC.W = V.W;
			IdleBranch();
		}
	}

	void BranchLong()
	{
		U.L = Fetch();
		U.H = Fetch();
		V.W = (uint32)((int32)PC.d + (int32)(int16)U.W);
		LastCycle(); Idle();
		PC.W = V.W;
		IdleBranch();
	}

	void JumpShort()
	{
		W.L = Fetch();
		LastCycle(); W.H = Fetch();
		PC.W = W.W;
		IdleJump();
	}

	void JumpLong()
	{
		V.L = Fetch();
		V.H = Fetch();
		LastCycle(); V.B = Fetch();
		PC.D = V.D;
		IdleJump();
	}

	void JumpIndirect()
	{
		V.L = Fetch();
		V.H = Fetch();
		W.L = Read((V.W + 0) & 0xffff);
		LastCycle(); W.H = Read((V.W + 1) & 0xffff);
		PC.W = W.W;
		IdleJump();
	}

	void JumpIndexedIndirect()
	{
		V.L = Fetch();
		V.H = Fetch();
		Idle();
		W.L = Read((PC.B << 16) | ((V.W + X.w + 0) & 0xffff));
		LastCycle(); W.H = Read((PC.B << 16) | ((V.W + X.w + 1) & 0xffff));
		PC.W = W.W;
		IdleJump();
	}

	void JumpIndirectLong()
	{
		U.L = Fetch();
		U.H = Fetch();
		V.L = Read((U.W + 0) & 0xffff);
		V.H = Read((U.W + 1) & 0xffff);
		LastCycle(); V.B = Read((U.W + 2) & 0xffff);
		PC.D = V.D;
		IdleJump();
	}

	void CallShort()
	{
		W.L = Fetch();
		W.H = Fetch();
		Idle();
		PC.W = PC.W - 1;
		Push(PC.H);
		LastCycle(); Push(PC.L);
		PC.W = W.W;
		IdleJump();
	}

	void CallLong()
	{
		V.L = Fetch();
		V.H = Fetch();
		PushN(PC.B);
		Idle();
		V.B = Fetch();
		PC.W = PC.W - 1;
		PushN(PC.H);
		LastCycle(); PushN(PC.L);
		PC.D = V.D;
		if (EF) S.H = 0x01;
		IdleJump();
	}

	void CallIndexedIndirect()
	{
		V.L = Fetch();
		PushN(PC.H);
		PushN(PC.L);
		V.H = Fetch();
		Idle();
		W.L = Read((PC.B << 16) | ((V.W + X.w + 0) & 0xffff));
		LastCycle(); W.H = Read((PC.B << 16) | ((V.W + X.w + 1) & 0xffff));
		PC.W = W.W;
		if (EF) S.H = 0x01;
		IdleJump();
	}

	void ReturnInterrupt()
	{
		Idle();
		Idle();
		SetP(Pull());
		if (EF) { XF = true; MF = true; }
		if (XF) { X.H = 0; Y.H = 0; }
		PC.L = Pull();
		if (EF)
		{
			LastCycle(); PC.H = Pull();
		}
		else
		{
			PC.H = Pull();
			LastCycle(); PC.B = Pull();
		}
		IdleJump();
	}

	void ReturnShort()
	{
		Idle();
		Idle();
		W.L = Pull();
		W.H = Pull();
		LastCycle(); Idle();
		PC.W = W.W;
		PC.W = PC.W + 1;
		IdleJump();
	}

	void ReturnLong()
	{
		Idle();
		Idle();
		V.L = PullN();
		V.H = PullN();
		LastCycle(); V.B = PullN();
		PC.D = V.D;
		PC.W = PC.W + 1;
		if (EF) S.H = 0x01;
		IdleJump();
	}

	// ---- instructions-other.cpp ----
	void BitImmediate(bool wide)
	{
		if (!wide)
		{
			LastCycle(); U.L = Fetch();
			ZF = (U.L & A.L) == 0;
		}
		else
		{
			U.L = Fetch();
			LastCycle(); U.H = Fetch();
			ZF = (U.W & A.w) == 0;
		}
	}

	void NoOperation() { LastCycle(); IdleIRQ(); }
	void Prefix() { LastCycle(); Fetch(); }

	void ExchangeBA()
	{
		Idle();
		LastCycle(); Idle();
		A.W = (A.w >> 8) | (A.w << 8);
		ZF = A.L == 0;
		NF = (A.L & 0x80) != 0;
	}

	void BlockMove(bool wide, int32 adjust)
	{
		U.B = Fetch();
		V.B = Fetch();
		B = U.B;
		W.L = Read((V.B << 16) | X.w);
		Write((U.B << 16) | Y.w, (uint8)W.L);
		Idle();
		if (!wide) { X.L = (uint32)((int32)X.L + adjust); Y.L = (uint32)((int32)Y.L + adjust); }
		else { X.W = (uint32)((int32)X.w + adjust); Y.W = (uint32)((int32)Y.w + adjust); }
		LastCycle(); Idle();
		uint32 a = A.w;
		A.W = a - 1;
		if (a != 0) PC.W = PC.W - 3;
	}

	void InterruptOp(uint32 vector)
	{
		Fetch();
		if (!EF) Push(PC.B);
		Push(PC.H);
		Push(PC.L);
		Push(GetP());
		IF = true;
		DF = false;
		PC.L = Read((vector + 0) & 0xffff);
		LastCycle(); PC.H = Read((vector + 1) & 0xffff);
		PC.B = 0;
	}

	public void InstructionStop()
	{
		Stp = true;
		while (Stp && !Synchronizing())
		{
			LastCycle(); Idle();
		}
	}

	public void InstructionWait()
	{
		Wai = true;
		while (Wai && !Synchronizing())
		{
			LastCycle(); Idle();
		}
		Idle();
	}

	void ExchangeCE()
	{
		LastCycle(); IdleIRQ();
		let t = CF; CF = EF; EF = t;
		if (EF)
		{
			XF = true;
			MF = true;
			X.H = 0;
			Y.H = 0;
			S.H = 0x01;
		}
	}

	void SetFlag(ref bool flag) { LastCycle(); IdleIRQ(); flag = true; }
	void ClearFlag(ref bool flag) { LastCycle(); IdleIRQ(); flag = false; }

	void ResetP()
	{
		W.L = Fetch();
		LastCycle(); Idle();
		SetP(GetP() & ~W.L);
		if (EF) { XF = true; MF = true; }
		if (XF) { X.H = 0; Y.H = 0; }
	}

	void SetPOp()
	{
		W.L = Fetch();
		LastCycle(); Idle();
		SetP(GetP() | W.L);
		if (EF) { XF = true; MF = true; }
		if (XF) { X.H = 0; Y.H = 0; }
	}

	void Transfer(bool wide, uint32 F, ref R16 T)
	{
		LastCycle(); IdleIRQ();
		if (!wide) { T.L = F & 0xff; ZF = T.L == 0; NF = (T.L & 0x80) != 0; }
		else { T.W = F; ZF = T.w == 0; NF = (T.w & 0x8000) != 0; }
	}

	void Transfer16(uint32 F, ref R16 T)
	{
		LastCycle(); IdleIRQ();
		T.W = F;
		ZF = T.w == 0;
		NF = (T.w & 0x8000) != 0;
	}

	void TransferCS()
	{
		LastCycle(); IdleIRQ();
		S.W = A.w;
		if (EF) S.H = 0x01;
	}

	void TransferSX(bool wide)
	{
		LastCycle(); IdleIRQ();
		if (!wide) { X.L = S.L; ZF = X.L == 0; NF = (X.L & 0x80) != 0; }
		else { X.W = S.w; ZF = X.w == 0; NF = (X.w & 0x8000) != 0; }
	}

	void TransferXS()
	{
		LastCycle(); IdleIRQ();
		if (EF) S.L = X.L; else S.W = X.w;
	}

	void Push8(uint32 F)
	{
		Idle();
		LastCycle(); Push(F & 0xff);
	}

	void PushReg(bool wide, uint32 F)
	{
		if (!wide)
		{
			Idle();
			LastCycle(); Push(F & 0xff);
		}
		else
		{
			Idle();
			Push((F >> 8) & 0xff);
			LastCycle(); Push(F & 0xff);
		}
	}

	void PushD()
	{
		Idle();
		PushN(D.H);
		LastCycle(); PushN(D.L);
		if (EF) S.H = 0x01;
	}

	void PullReg(bool wide, ref R16 T)
	{
		if (!wide)
		{
			Idle();
			Idle();
			LastCycle(); T.L = Pull();
			ZF = T.L == 0; NF = (T.L & 0x80) != 0;
		}
		else
		{
			Idle();
			Idle();
			T.L = Pull();
			LastCycle(); T.H = Pull();
			ZF = T.w == 0; NF = (T.w & 0x8000) != 0;
		}
	}

	void PullD()
	{
		Idle();
		Idle();
		D.L = PullN();
		LastCycle(); D.H = PullN();
		ZF = D.w == 0;
		NF = (D.w & 0x8000) != 0;
		if (EF) S.H = 0x01;
	}

	void PullB()
	{
		Idle();
		Idle();
		LastCycle(); B = PullN();
		ZF = B == 0;
		NF = (B & 0x80) != 0;
		if (EF) S.H = 0x01;
	}

	void PullP()
	{
		Idle();
		Idle();
		LastCycle(); SetP(Pull());
		if (EF) { XF = true; MF = true; }
		if (XF) { X.H = 0; Y.H = 0; }
	}

	void PushEffectiveAddress()
	{
		W.L = Fetch();
		W.H = Fetch();
		PushN(W.H);
		LastCycle(); PushN(W.L);
		if (EF) S.H = 0x01;
	}

	void PushEffectiveIndirectAddress()
	{
		U.L = Fetch();
		Idle2();
		W.L = ReadDirectN(U.L + 0);
		W.H = ReadDirectN(U.L + 1);
		PushN(W.H);
		LastCycle(); PushN(W.L);
		if (EF) S.H = 0x01;
	}

	void PushEffectiveRelativeAddress()
	{
		V.L = Fetch();
		V.H = Fetch();
		Idle();
		W.W = (uint32)((int32)PC.d + (int32)(int16)V.W);
		PushN(W.H);
		LastCycle(); PushN(W.L);
		if (EF) S.H = 0x01;
	}

	// ---- instruction.cpp ----
	public virtual void Interrupt()
	{
		Read(PC.d);
		Idle();
		if (!EF) Push(PC.B);
		Push(PC.H);
		Push(PC.L);
		Push(EF ? (GetP() & ~0x10U) : GetP());
		IF = true;
		DF = false;
		PC.L = Read((Vector + 0) & 0xffff);
		LastCycle(); PC.H = Read((Vector + 1) & 0xffff);
		PC.B = 0;
		IdleJump();
	}

	public void Instruction()
	{
		bool m = !MF; // true = 16-bit accumulator
		bool x = !XF; // true = 16-bit index registers
		switch (Fetch())
		{
		case 0x00: InterruptOp(EF ? 0xfffe : 0xffe6); // emulation mode lacks BRK vector; uses IRQ vector instead
		case 0x01: IndexedIndirectRead(.ORA, m);
		case 0x02: InterruptOp(EF ? 0xfff4 : 0xffe4);
		case 0x03: StackRead(.ORA, m);
		case 0x04: DirectModify(.TSB, m);
		case 0x05: DirectRead(.ORA, m);
		case 0x06: DirectModify(.ASL, m);
		case 0x07: IndirectLongRead(.ORA, m);
		case 0x08: Push8(GetP());
		case 0x09: ImmediateRead(.ORA, m);
		case 0x0a: ImpliedModify(.ASL, m, ref A);
		case 0x0b: PushD();
		case 0x0c: BankModify(.TSB, m);
		case 0x0d: BankRead(.ORA, m);
		case 0x0e: BankModify(.ASL, m);
		case 0x0f: LongRead(.ORA, m);
		case 0x10: Branch(!NF);
		case 0x11: IndirectIndexedRead(.ORA, m);
		case 0x12: IndirectRead(.ORA, m);
		case 0x13: IndirectStackRead(.ORA, m);
		case 0x14: DirectModify(.TRB, m);
		case 0x15: DirectReadI(.ORA, m, X.w);
		case 0x16: DirectIndexedModify(.ASL, m);
		case 0x17: IndirectLongRead(.ORA, m, Y.w);
		case 0x18: ClearFlag(ref CF);
		case 0x19: BankReadI(.ORA, m, Y.w);
		case 0x1a: ImpliedModify(.INC, m, ref A);
		case 0x1b: TransferCS();
		case 0x1c: BankModify(.TRB, m);
		case 0x1d: BankReadI(.ORA, m, X.w);
		case 0x1e: BankIndexedModify(.ASL, m);
		case 0x1f: LongRead(.ORA, m, X.w);
		case 0x20: CallShort();
		case 0x21: IndexedIndirectRead(.AND, m);
		case 0x22: CallLong();
		case 0x23: StackRead(.AND, m);
		case 0x24: DirectRead(.BIT, m);
		case 0x25: DirectRead(.AND, m);
		case 0x26: DirectModify(.ROL, m);
		case 0x27: IndirectLongRead(.AND, m);
		case 0x28: PullP();
		case 0x29: ImmediateRead(.AND, m);
		case 0x2a: ImpliedModify(.ROL, m, ref A);
		case 0x2b: PullD();
		case 0x2c: BankRead(.BIT, m);
		case 0x2d: BankRead(.AND, m);
		case 0x2e: BankModify(.ROL, m);
		case 0x2f: LongRead(.AND, m);
		case 0x30: Branch(NF);
		case 0x31: IndirectIndexedRead(.AND, m);
		case 0x32: IndirectRead(.AND, m);
		case 0x33: IndirectStackRead(.AND, m);
		case 0x34: DirectReadI(.BIT, m, X.w);
		case 0x35: DirectReadI(.AND, m, X.w);
		case 0x36: DirectIndexedModify(.ROL, m);
		case 0x37: IndirectLongRead(.AND, m, Y.w);
		case 0x38: SetFlag(ref CF);
		case 0x39: BankReadI(.AND, m, Y.w);
		case 0x3a: ImpliedModify(.DEC, m, ref A);
		case 0x3b: Transfer16(S.w, ref A);
		case 0x3c: BankReadI(.BIT, m, X.w);
		case 0x3d: BankReadI(.AND, m, X.w);
		case 0x3e: BankIndexedModify(.ROL, m);
		case 0x3f: LongRead(.AND, m, X.w);
		case 0x40: ReturnInterrupt();
		case 0x41: IndexedIndirectRead(.EOR, m);
		case 0x42: Prefix();
		case 0x43: StackRead(.EOR, m);
		case 0x44: BlockMove(x, -1);
		case 0x45: DirectRead(.EOR, m);
		case 0x46: DirectModify(.LSR, m);
		case 0x47: IndirectLongRead(.EOR, m);
		case 0x48: PushReg(m, A.w);
		case 0x49: ImmediateRead(.EOR, m);
		case 0x4a: ImpliedModify(.LSR, m, ref A);
		case 0x4b: Push8(PC.B);
		case 0x4c: JumpShort();
		case 0x4d: BankRead(.EOR, m);
		case 0x4e: BankModify(.LSR, m);
		case 0x4f: LongRead(.EOR, m);
		case 0x50: Branch(!VF);
		case 0x51: IndirectIndexedRead(.EOR, m);
		case 0x52: IndirectRead(.EOR, m);
		case 0x53: IndirectStackRead(.EOR, m);
		case 0x54: BlockMove(x, 1);
		case 0x55: DirectReadI(.EOR, m, X.w);
		case 0x56: DirectIndexedModify(.LSR, m);
		case 0x57: IndirectLongRead(.EOR, m, Y.w);
		case 0x58: ClearFlag(ref IF);
		case 0x59: BankReadI(.EOR, m, Y.w);
		case 0x5a: PushReg(x, Y.w);
		case 0x5b: Transfer16(A.w, ref D);
		case 0x5c: JumpLong();
		case 0x5d: BankReadI(.EOR, m, X.w);
		case 0x5e: BankIndexedModify(.LSR, m);
		case 0x5f: LongRead(.EOR, m, X.w);
		case 0x60: ReturnShort();
		case 0x61: IndexedIndirectRead(.ADC, m);
		case 0x62: PushEffectiveRelativeAddress();
		case 0x63: StackRead(.ADC, m);
		case 0x64: DirectWrite(m, Z.w);
		case 0x65: DirectRead(.ADC, m);
		case 0x66: DirectModify(.ROR, m);
		case 0x67: IndirectLongRead(.ADC, m);
		case 0x68: PullReg(m, ref A);
		case 0x69: ImmediateRead(.ADC, m);
		case 0x6a: ImpliedModify(.ROR, m, ref A);
		case 0x6b: ReturnLong();
		case 0x6c: JumpIndirect();
		case 0x6d: BankRead(.ADC, m);
		case 0x6e: BankModify(.ROR, m);
		case 0x6f: LongRead(.ADC, m);
		case 0x70: Branch(VF);
		case 0x71: IndirectIndexedRead(.ADC, m);
		case 0x72: IndirectRead(.ADC, m);
		case 0x73: IndirectStackRead(.ADC, m);
		case 0x74: DirectWriteI(m, Z.w, X.w);
		case 0x75: DirectReadI(.ADC, m, X.w);
		case 0x76: DirectIndexedModify(.ROR, m);
		case 0x77: IndirectLongRead(.ADC, m, Y.w);
		case 0x78: SetFlag(ref IF);
		case 0x79: BankReadI(.ADC, m, Y.w);
		case 0x7a: PullReg(x, ref Y);
		case 0x7b: Transfer16(D.w, ref A);
		case 0x7c: JumpIndexedIndirect();
		case 0x7d: BankReadI(.ADC, m, X.w);
		case 0x7e: BankIndexedModify(.ROR, m);
		case 0x7f: LongRead(.ADC, m, X.w);
		case 0x80: Branch(true);
		case 0x81: IndexedIndirectWrite(m);
		case 0x82: BranchLong();
		case 0x83: StackWrite(m);
		case 0x84: DirectWrite(x, Y.w);
		case 0x85: DirectWrite(m, A.w);
		case 0x86: DirectWrite(x, X.w);
		case 0x87: IndirectLongWrite(m);
		case 0x88: ImpliedModify(.DEC, x, ref Y);
		case 0x89: BitImmediate(m);
		case 0x8a: Transfer(m, X.w, ref A);
		case 0x8b: Push8(B);
		case 0x8c: BankWrite(x, Y.w);
		case 0x8d: BankWrite(m, A.w);
		case 0x8e: BankWrite(x, X.w);
		case 0x8f: LongWrite(m);
		case 0x90: Branch(!CF);
		case 0x91: IndirectIndexedWrite(m);
		case 0x92: IndirectWrite(m);
		case 0x93: IndirectStackWrite(m);
		case 0x94: DirectWriteI(x, Y.w, X.w);
		case 0x95: DirectWriteI(m, A.w, X.w);
		case 0x96: DirectWriteI(x, X.w, Y.w);
		case 0x97: IndirectLongWrite(m, Y.w);
		case 0x98: Transfer(m, Y.w, ref A);
		case 0x99: BankWriteI(m, A.w, Y.w);
		case 0x9a: TransferXS();
		case 0x9b: Transfer(x, X.w, ref Y);
		case 0x9c: BankWrite(m, Z.w);
		case 0x9d: BankWriteI(m, A.w, X.w);
		case 0x9e: BankWriteI(m, Z.w, X.w);
		case 0x9f: LongWrite(m, X.w);
		case 0xa0: ImmediateRead(.LDY, x);
		case 0xa1: IndexedIndirectRead(.LDA, m);
		case 0xa2: ImmediateRead(.LDX, x);
		case 0xa3: StackRead(.LDA, m);
		case 0xa4: DirectRead(.LDY, x);
		case 0xa5: DirectRead(.LDA, m);
		case 0xa6: DirectRead(.LDX, x);
		case 0xa7: IndirectLongRead(.LDA, m);
		case 0xa8: Transfer(x, A.w, ref Y);
		case 0xa9: ImmediateRead(.LDA, m);
		case 0xaa: Transfer(x, A.w, ref X);
		case 0xab: PullB();
		case 0xac: BankRead(.LDY, x);
		case 0xad: BankRead(.LDA, m);
		case 0xae: BankRead(.LDX, x);
		case 0xaf: LongRead(.LDA, m);
		case 0xb0: Branch(CF);
		case 0xb1: IndirectIndexedRead(.LDA, m);
		case 0xb2: IndirectRead(.LDA, m);
		case 0xb3: IndirectStackRead(.LDA, m);
		case 0xb4: DirectReadI(.LDY, x, X.w);
		case 0xb5: DirectReadI(.LDA, m, X.w);
		case 0xb6: DirectReadI(.LDX, x, Y.w);
		case 0xb7: IndirectLongRead(.LDA, m, Y.w);
		case 0xb8: ClearFlag(ref VF);
		case 0xb9: BankReadI(.LDA, m, Y.w);
		case 0xba: TransferSX(x);
		case 0xbb: Transfer(x, Y.w, ref X);
		case 0xbc: BankReadI(.LDY, x, X.w);
		case 0xbd: BankReadI(.LDA, m, X.w);
		case 0xbe: BankReadI(.LDX, x, Y.w);
		case 0xbf: LongRead(.LDA, m, X.w);
		case 0xc0: ImmediateRead(.CPY, x);
		case 0xc1: IndexedIndirectRead(.CMP, m);
		case 0xc2: ResetP();
		case 0xc3: StackRead(.CMP, m);
		case 0xc4: DirectRead(.CPY, x);
		case 0xc5: DirectRead(.CMP, m);
		case 0xc6: DirectModify(.DEC, m);
		case 0xc7: IndirectLongRead(.CMP, m);
		case 0xc8: ImpliedModify(.INC, x, ref Y);
		case 0xc9: ImmediateRead(.CMP, m);
		case 0xca: ImpliedModify(.DEC, x, ref X);
		case 0xcb: InstructionWait();
		case 0xcc: BankRead(.CPY, x);
		case 0xcd: BankRead(.CMP, m);
		case 0xce: BankModify(.DEC, m);
		case 0xcf: LongRead(.CMP, m);
		case 0xd0: Branch(!ZF);
		case 0xd1: IndirectIndexedRead(.CMP, m);
		case 0xd2: IndirectRead(.CMP, m);
		case 0xd3: IndirectStackRead(.CMP, m);
		case 0xd4: PushEffectiveIndirectAddress();
		case 0xd5: DirectReadI(.CMP, m, X.w);
		case 0xd6: DirectIndexedModify(.DEC, m);
		case 0xd7: IndirectLongRead(.CMP, m, Y.w);
		case 0xd8: ClearFlag(ref DF);
		case 0xd9: BankReadI(.CMP, m, Y.w);
		case 0xda: PushReg(x, X.w);
		case 0xdb: InstructionStop();
		case 0xdc: JumpIndirectLong();
		case 0xdd: BankReadI(.CMP, m, X.w);
		case 0xde: BankIndexedModify(.DEC, m);
		case 0xdf: LongRead(.CMP, m, X.w);
		case 0xe0: ImmediateRead(.CPX, x);
		case 0xe1: IndexedIndirectRead(.SBC, m);
		case 0xe2: SetPOp();
		case 0xe3: StackRead(.SBC, m);
		case 0xe4: DirectRead(.CPX, x);
		case 0xe5: DirectRead(.SBC, m);
		case 0xe6: DirectModify(.INC, m);
		case 0xe7: IndirectLongRead(.SBC, m);
		case 0xe8: ImpliedModify(.INC, x, ref X);
		case 0xe9: ImmediateRead(.SBC, m);
		case 0xea: NoOperation();
		case 0xeb: ExchangeBA();
		case 0xec: BankRead(.CPX, x);
		case 0xed: BankRead(.SBC, m);
		case 0xee: BankModify(.INC, m);
		case 0xef: LongRead(.SBC, m);
		case 0xf0: Branch(ZF);
		case 0xf1: IndirectIndexedRead(.SBC, m);
		case 0xf2: IndirectRead(.SBC, m);
		case 0xf3: IndirectStackRead(.SBC, m);
		case 0xf4: PushEffectiveAddress();
		case 0xf5: DirectReadI(.SBC, m, X.w);
		case 0xf6: DirectIndexedModify(.INC, m);
		case 0xf7: IndirectLongRead(.SBC, m, Y.w);
		case 0xf8: SetFlag(ref DF);
		case 0xf9: BankReadI(.SBC, m, Y.w);
		case 0xfa: PullReg(x, ref X);
		case 0xfb: ExchangeCE();
		case 0xfc: CallIndexedIndirect();
		case 0xfd: BankReadI(.SBC, m, X.w);
		case 0xfe: BankIndexedModify(.INC, m);
		case 0xff: LongRead(.SBC, m, X.w);
		}
	}
}
