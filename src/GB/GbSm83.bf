// Ported from ares (ISC license), ares/component/processor/sm83/*
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// The SM83 core. ares keeps it as a base class (SM83) of the GB CPU thread; here it is the first half of the
// partial class GbCpu. Differences from ares: the opcode tables are decoded by bit fields instead of one
// macro line per opcode (same behaviour, same bus access order), and HALT / STOP only set their flag: the
// loops `while(r.halt) halt();` / `while(r.stop) stop();` live in GbCpu.Main() so that a frame can always end.
using System;

namespace BeefEmu.GB;

extension GbCpu
{
	public uint8 mA, mF, mB, mC, mD, mE, mH, mL;
	public uint16 mSp, mPc;
	public bool mEi, mHalt, mStop, mIme;
	public bool mHaltBug; // set if the halt bug occurs

	public uint16 AF { get => (uint16)((int)mA << 8 | mF); set { mA = (uint8)(value >> 8); mF = (uint8)(value & 0xf0); } }
	public uint16 BC { get => (uint16)((int)mB << 8 | mC); set { mB = (uint8)(value >> 8); mC = (uint8)value; } }
	public uint16 DE { get => (uint16)((int)mD << 8 | mE); set { mD = (uint8)(value >> 8); mE = (uint8)value; } }
	public uint16 HL { get => (uint16)((int)mH << 8 | mL); set { mH = (uint8)(value >> 8); mL = (uint8)value; } }

	[Inline] bool CF => (mF & 0x10) != 0;
	[Inline] bool HF => (mF & 0x20) != 0;
	[Inline] bool NF => (mF & 0x40) != 0;
	[Inline] bool ZF => (mF & 0x80) != 0;
	[Inline] void SetCF(bool v) { mF = v ? (uint8)(mF | 0x10) : (uint8)(mF & 0xef); }
	[Inline] void SetHF(bool v) { mF = v ? (uint8)(mF | 0x20) : (uint8)(mF & 0xdf); }
	[Inline] void SetNF(bool v) { mF = v ? (uint8)(mF | 0x40) : (uint8)(mF & 0xbf); }
	[Inline] void SetZF(bool v) { mF = v ? (uint8)(mF | 0x80) : (uint8)(mF & 0x7f); }

	public void Sm83Power()
	{
		mA = 0; mF = 0; mB = 0; mC = 0; mD = 0; mE = 0; mH = 0; mL = 0;
		mSp = 0; mPc = 0;
		mEi = false; mHalt = false; mStop = false; mIme = false; mHaltBug = false;
	}

	// ---- memory.cpp ----------------------------------------------------------------------------

	uint8 Operand()
	{
		if (mHaltBug)
		{
			mHaltBug = false;
			return Read(mPc);
		}
		return Read(mPc++);
	}

	uint16 Operands()
	{
		int data = Operand();
		return (uint16)(data | (int)Operand() << 8);
	}

	void Store(uint16 address, uint16 data)
	{
		var address;
		Write(address++, (uint8)(data >> 0));
		Write(address++, (uint8)(data >> 8));
	}

	uint16 Pop()
	{
		int data = Read(mSp++);
		return (uint16)(data | (int)Read(mSp++) << 8);
	}

	void Push(uint16 data)
	{
		Write(--mSp, (uint8)(data >> 8));
		Write(--mSp, (uint8)(data >> 0));
	}

	// ---- algorithms.cpp ------------------------------------------------------------------------

	public uint8 ALU_Add(uint8 target, uint8 source, bool carry = false)
	{
		int c = carry ? 1 : 0;
		int x = (int)target + (int)source + c;
		int y = (target & 15) + (source & 15) + c;
		SetCF(x > 0xff);
		SetHF(y > 0x0f);
		SetNF(false);
		SetZF((x & 0xff) == 0);
		return (uint8)x;
	}

	uint8 ALU_And(uint8 target, uint8 source)
	{
		uint8 t = target & source;
		SetCF(false); SetHF(true); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	void ALU_Bit(int index, uint8 target)
	{
		SetHF(true);
		SetNF(false);
		SetZF(((target >> index) & 1) == 0);
	}

	void ALU_Cp(uint8 target, uint8 source)
	{
		int x = (int)target - (int)source;
		int y = (target & 15) - (source & 15);
		SetCF(x < 0);
		SetHF(y < 0);
		SetNF(true);
		SetZF((x & 0xff) == 0);
	}

	uint8 ALU_Dec(uint8 target)
	{
		uint8 t = (uint8)(target - 1);
		SetHF((t & 15) == 0x0f);
		SetNF(true);
		SetZF(t == 0);
		return t;
	}

	uint8 ALU_Inc(uint8 target)
	{
		uint8 t = (uint8)(target + 1);
		SetHF((t & 15) == 0x00);
		SetNF(false);
		SetZF(t == 0);
		return t;
	}

	uint8 ALU_Or(uint8 target, uint8 source)
	{
		uint8 t = target | source;
		SetCF(false); SetHF(false); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	uint8 ALU_Rl(uint8 target)
	{
		bool carry = (target & 0x80) != 0;
		uint8 t = (uint8)((int)target << 1 | (CF ? 1 : 0));
		SetCF(carry); SetHF(false); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	uint8 ALU_Rlc(uint8 target)
	{
		uint8 t = (uint8)((int)target << 1 | (int)target >> 7);
		SetCF((t & 1) != 0); SetHF(false); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	uint8 ALU_Rr(uint8 target)
	{
		bool carry = (target & 1) != 0;
		uint8 t = (uint8)((CF ? 0x80 : 0) | (int)target >> 1);
		SetCF(carry); SetHF(false); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	uint8 ALU_Rrc(uint8 target)
	{
		uint8 t = (uint8)((int)target << 7 | (int)target >> 1);
		SetCF((t & 0x80) != 0); SetHF(false); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	uint8 ALU_Sla(uint8 target)
	{
		bool carry = (target & 0x80) != 0;
		uint8 t = (uint8)((int)target << 1);
		SetCF(carry); SetHF(false); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	uint8 ALU_Sra(uint8 target)
	{
		bool carry = (target & 1) != 0;
		uint8 t = (uint8)((int)(int8)target >> 1);
		SetCF(carry); SetHF(false); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	uint8 ALU_Srl(uint8 target)
	{
		bool carry = (target & 1) != 0;
		uint8 t = (uint8)((int)target >> 1);
		SetCF(carry); SetHF(false); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	public uint8 ALU_Sub(uint8 target, uint8 source, bool carry = false)
	{
		int c = carry ? 1 : 0;
		int x = (int)target - (int)source - c;
		int y = (target & 15) - (source & 15) - c;
		SetCF(x < 0);
		SetHF(y < 0);
		SetNF(true);
		SetZF((x & 0xff) == 0);
		return (uint8)x;
	}

	uint8 ALU_Swap(uint8 target)
	{
		uint8 t = (uint8)((int)target << 4 | (int)target >> 4);
		SetCF(false); SetHF(false); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	uint8 ALU_Xor(uint8 target, uint8 source)
	{
		uint8 t = target ^ source;
		SetCF(false); SetHF(false); SetNF(false);
		SetZF(t == 0);
		return t;
	}

	// ---- register access by opcode field (B C D E H L (HL) A) ---------------------------------------

	[Inline] uint8 GetR(int i)
	{
		switch (i)
		{
		case 0: return mB;
		case 1: return mC;
		case 2: return mD;
		case 3: return mE;
		case 4: return mH;
		case 5: return mL;
		default: return mA;
		}
	}

	[Inline] void SetR(int i, uint8 v)
	{
		switch (i)
		{
		case 0: mB = v;
		case 1: mC = v;
		case 2: mD = v;
		case 3: mE = v;
		case 4: mH = v;
		case 5: mL = v;
		default: mA = v;
		}
	}

	// 16-bit register pair by opcode field (BC DE HL SP)
	[Inline] uint16 GetRR(int i)
	{
		switch (i)
		{
		case 0: return BC;
		case 1: return DE;
		case 2: return HL;
		default: return mSp;
		}
	}

	[Inline] void SetRR(int i, uint16 v)
	{
		switch (i)
		{
		case 0: BC = v;
		case 1: DE = v;
		case 2: HL = v;
		default: mSp = v;
		}
	}

	[Inline] bool Cond(int i)
	{
		switch (i)
		{
		case 0: return !ZF;
		case 1: return ZF;
		case 2: return !CF;
		default: return CF;
		}
	}

	// accumulator ALU operation selected by opcode bits 3-5: ADD ADC SUB SBC AND XOR OR CP
	void AluOp(int op, uint8 source)
	{
		switch (op)
		{
		case 0: mA = ALU_Add(mA, source);
		case 1: mA = ALU_Add(mA, source, CF);
		case 2: mA = ALU_Sub(mA, source);
		case 3: mA = ALU_Sub(mA, source, CF);
		case 4: mA = ALU_And(mA, source);
		case 5: mA = ALU_Xor(mA, source);
		case 6: mA = ALU_Or(mA, source);
		default: ALU_Cp(mA, source);
		}
	}

	void InstructionDAA()
	{
		int a = mA;
		if (!NF)
		{
			if (HF || (mA & 15) > 0x09) a += 0x06;
			if (CF || mA > 0x99)
			{
				a += 0x60;
				SetCF(true);
			}
		}
		else
		{
			if (HF) a -= 0x06;
			if (CF) a -= 0x60;
		}
		mA = (uint8)a;
		SetHF(false);
		SetZF(mA == 0);
	}

	// ---- instruction.cpp / instructions.cpp ----------------------------------------------------

	public void Instruction()
	{
		int opcode = Operand();

		// 0x40-0x7f: LD r,r' (0x76 is HALT)
		if (opcode >= 0x40 && opcode < 0x80)
		{
			if (opcode == 0x76)
			{
				mHalt = true;
				HaltBugTrigger();
				return;
			}
			int dst = (opcode >> 3) & 7;
			int src = opcode & 7;
			if (dst == 6) Write(HL, GetR(src));
			else if (src == 6) SetR(dst, Read(HL));
			else SetR(dst, GetR(src));
			return;
		}

		// 0x80-0xbf: ALU A,r
		if (opcode >= 0x80 && opcode < 0xc0)
		{
			int src = opcode & 7;
			uint8 v = src == 6 ? Read(HL) : GetR(src);
			AluOp((opcode >> 3) & 7, v);
			return;
		}

		switch (opcode)
		{
		case 0x00: {} // NOP
		case 0x01, 0x11, 0x21, 0x31: // LD rr,d16
			SetRR(opcode >> 4, Operands());
		case 0x02: Write(BC, mA);
		case 0x12: Write(DE, mA);
		case 0x0a: mA = Read(BC);
		case 0x1a: mA = Read(DE);
		case 0x03, 0x13, 0x23, 0x33: // INC rr
			Idle();
			SetRR(opcode >> 4, (uint16)(GetRR(opcode >> 4) + 1));
		case 0x0b, 0x1b, 0x2b, 0x3b: // DEC rr
			Idle();
			SetRR(opcode >> 4, (uint16)(GetRR(opcode >> 4) - 1));
		case 0x04, 0x0c, 0x14, 0x1c, 0x24, 0x2c, 0x3c: // INC r
			SetR((opcode >> 3) & 7, ALU_Inc(GetR((opcode >> 3) & 7)));
		case 0x05, 0x0d, 0x15, 0x1d, 0x25, 0x2d, 0x3d: // DEC r
			SetR((opcode >> 3) & 7, ALU_Dec(GetR((opcode >> 3) & 7)));
		case 0x34: // INC (HL)
			{ uint8 d = Read(HL); Write(HL, ALU_Inc(d)); }
		case 0x35: // DEC (HL)
			{ uint8 d = Read(HL); Write(HL, ALU_Dec(d)); }
		case 0x06, 0x0e, 0x16, 0x1e, 0x26, 0x2e, 0x3e: // LD r,d8
			SetR((opcode >> 3) & 7, Operand());
		case 0x36: Write(HL, Operand());
		case 0x07: mA = ALU_Rlc(mA); SetZF(false); // RLCA
		case 0x0f: mA = ALU_Rrc(mA); SetZF(false); // RRCA
		case 0x17: mA = ALU_Rl(mA); SetZF(false); // RLA
		case 0x1f: mA = ALU_Rr(mA); SetZF(false); // RRA
		case 0x08: Store(Operands(), mSp); // LD (a16),SP
		case 0x09, 0x19, 0x29, 0x39: // ADD HL,rr
			{
				uint16 source = GetRR(opcode >> 4);
				Idle();
				uint16 target = HL;
				int x = (int)target + (int)source;
				int y = (target & 0xfff) + (source & 0xfff);
				HL = (uint16)x;
				SetCF(x > 0xffff);
				SetHF(y > 0x0fff);
				SetNF(false);
			}
		case 0x10: // STOP
			if (Stoppable()) mStop = true;
		case 0x18: // JR e
			{
				uint8 data = Operand();
				Idle();
				mPc = (uint16)((int)mPc + (int)(int8)data);
			}
		case 0x20, 0x28, 0x30, 0x38: // JR cc,e
			{
				uint8 data = Operand();
				if (Cond((opcode >> 3) & 3))
				{
					Idle();
					mPc = (uint16)((int)mPc + (int)(int8)data);
				}
			}
		case 0x22: { var hl = HL; HL = (uint16)(hl + 1); Write(hl, mA); }
		case 0x2a: { var hl = HL; HL = (uint16)(hl + 1); mA = Read(hl); }
		case 0x32: { var hl = HL; HL = (uint16)(hl - 1); Write(hl, mA); }
		case 0x3a: { var hl = HL; HL = (uint16)(hl - 1); mA = Read(hl); }
		case 0x27: InstructionDAA();
		case 0x2f: mA = ~mA; SetHF(true); SetNF(true); // CPL
		case 0x37: SetCF(true); SetHF(false); SetNF(false); // SCF
		case 0x3f: SetCF(!CF); SetHF(false); SetNF(false); // CCF
		case 0xc0, 0xc8, 0xd0, 0xd8: // RET cc
			{
				Idle();
				if (Cond((opcode >> 3) & 3))
				{
					mPc = Pop();
					Idle();
				}
			}
		case 0xc9: // RET
			{
				uint16 address = Pop();
				Idle();
				mPc = address;
			}
		case 0xd9: // RETI
			{
				uint16 address = Pop();
				Idle();
				mPc = address;
				mIme = true;
			}
		case 0xc1, 0xd1, 0xe1: // POP rr
			SetRR((opcode >> 4) & 3, Pop());
		case 0xf1: AF = (uint16)(Pop() & 0xfff0); // POP AF: flag bits 0-3 are forced to zero
		case 0xc5, 0xd5, 0xe5: // PUSH rr
			Idle();
			Push(GetRR((opcode >> 4) & 3));
		case 0xf5: Idle(); Push(AF);
		case 0xc2, 0xca, 0xd2, 0xda: // JP cc,a16
			{
				uint16 address = Operands();
				if (Cond((opcode >> 3) & 3))
				{
					Idle();
					mPc = address;
				}
			}
		case 0xc3:
			{
				uint16 address = Operands();
				Idle();
				mPc = address;
			}
		case 0xe9: mPc = HL;
		case 0xc4, 0xcc, 0xd4, 0xdc: // CALL cc,a16
			{
				uint16 address = Operands();
				if (Cond((opcode >> 3) & 3))
				{
					Idle();
					Push(mPc);
					mPc = address;
				}
			}
		case 0xcd:
			{
				uint16 address = Operands();
				Idle();
				Push(mPc);
				mPc = address;
			}
		case 0xc6: mA = ALU_Add(mA, Operand());
		case 0xce: mA = ALU_Add(mA, Operand(), CF);
		case 0xd6: mA = ALU_Sub(mA, Operand());
		case 0xde: mA = ALU_Sub(mA, Operand(), CF);
		case 0xe6: mA = ALU_And(mA, Operand());
		case 0xee: mA = ALU_Xor(mA, Operand());
		case 0xf6: mA = ALU_Or(mA, Operand());
		case 0xfe: ALU_Cp(mA, Operand());
		case 0xc7, 0xcf, 0xd7, 0xdf, 0xe7, 0xef, 0xf7, 0xff: // RST
			Idle();
			Push(mPc);
			mPc = (uint16)(opcode & 0x38);
		case 0xcb: InstructionCB();
		case 0xe0: Write((uint16)(0xff00 | (int)Operand()), mA);
		case 0xf0: mA = Read((uint16)(0xff00 | (int)Operand()));
		case 0xe2: Write((uint16)(0xff00 | (int)mC), mA);
		case 0xf2: mA = Read((uint16)(0xff00 | (int)mC));
		case 0xea: Write(Operands(), mA);
		case 0xfa: mA = Read(Operands());
		case 0xe8: // ADD SP,e
			{
				uint8 data = Operand();
				Idle();
				Idle();
				SetCF((mSp & 0xff) + (int)data > 0xff);
				SetHF((mSp & 15) + (data & 15) > 0x0f);
				SetNF(false); SetZF(false);
				mSp = (uint16)((int)mSp + (int)(int8)data);
			}
		case 0xf8: // LD HL,SP+e
			{
				uint8 data = Operand();
				Idle();
				SetCF((mSp & 0xff) + (int)data > 0xff);
				SetHF((mSp & 15) + (data & 15) > 0x0f);
				SetNF(false); SetZF(false);
				HL = (uint16)((int)mSp + (int)(int8)data);
			}
		case 0xf9: Idle(); mSp = HL;
		case 0xf3: mIme = false; // DI
		case 0xfb: mEi = true; // EI
		default: {} // unused opcodes act as NOP
		}
	}

	public void InstructionCB()
	{
		int opcode = Operand();
		int r = opcode & 7;
		int bit = (opcode >> 3) & 7;

		switch (opcode >> 6)
		{
		case 0:
			{
				// rotate / shift / swap group
				uint8 v = r == 6 ? Read(HL) : GetR(r);
				uint8 res;
				switch (bit)
				{
				case 0: res = ALU_Rlc(v);
				case 1: res = ALU_Rrc(v);
				case 2: res = ALU_Rl(v);
				case 3: res = ALU_Rr(v);
				case 4: res = ALU_Sla(v);
				case 5: res = ALU_Sra(v);
				case 6: res = ALU_Swap(v);
				default: res = ALU_Srl(v);
				}
				if (r == 6) Write(HL, res); else SetR(r, res);
			}
		case 1: // BIT
			{
				uint8 v = r == 6 ? Read(HL) : GetR(r);
				ALU_Bit(bit, v);
			}
		case 2: // RES
			{
				uint8 v = r == 6 ? Read(HL) : GetR(r);
				v = (uint8)(v & ~(1 << bit));
				if (r == 6) Write(HL, v); else SetR(r, v);
			}
		default: // SET
			{
				uint8 v = r == 6 ? Read(HL) : GetR(r);
				v = (uint8)(v | (1 << bit));
				if (r == 6) Write(HL, v); else SetR(r, v);
			}
		}
	}
}
