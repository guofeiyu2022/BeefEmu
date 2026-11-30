// Ported from ares (ISC license), ares/component/processor/mos6502/*
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// Cycle-accurate MOS 6502 core. Every bus access goes through Read()/Write(); the host (CPU class)
// advances the rest of the system from inside those calls. A line prefixed with LastCycle() in the
// original (the `L` macro) keeps the call at exactly the same position here.
using System;

namespace BeefEmu.FC;

abstract class Mos6502
{
	public enum Addr
	{
		Absolute, AbsoluteJMP, AbsoluteXRead, AbsoluteXWrite, AbsoluteYRead, AbsoluteYWrite,
		Immediate, Implied, Indirect, IndirectX, IndirectYRead, IndirectYWrite,
		Relative, ZeroPage, ZeroPageX, ZeroPageY
	}

	public enum Alg
	{
		AAC, AAX, ADC, AND, ANE, ARR, ASLA, ASLM, ASR, ATX, AXS, BCC, BCS, BEQ, BIT, BMI, BNE, BPL, BRK,
		BVC, BVS, CLC, CLD, CLI, CLV, CMP, CPX, CPY, DCP, DEC, DEX, DEY, EOR, INC, INX, INY, ISC, JAM,
		JMP, JSR, LAS, LAX, LDA, LDX, LDY, LSRA, LSRM, NOP, ORA, PHA, PHP, PLA, PLP, RLA, ROLA, ROLM,
		RORA, RORM, RRA, RTI, RTS, SBC, SEC, SED, SEI, SLO, SRE, STA, STX, STY, SXA, SYA, TAS, TAX,
		TAY, TSX, TXA, TXS, TYA
	}

	public bool BCD = true; // set to false to disable BCD mode in ADC, SBC

	public uint8 A;
	public uint8 X;
	public uint8 Y;
	public uint8 S;
	public bool C;
	public bool Z;
	public bool I;
	public bool D;
	public bool V;
	public bool N;
	public uint16 PC;
	public uint16 MAR;
	public uint8 MDR;

	public uint8 P
	{
		get
		{
			return (uint8)((C ? 1 : 0) | (Z ? 2 : 0) | (I ? 4 : 0) | (D ? 8 : 0) | (V ? 0x40 : 0) | (N ? 0x80 : 0));
		}
		set
		{
			C = (value & 1) != 0;
			Z = (value & 2) != 0;
			I = (value & 4) != 0;
			D = (value & 8) != 0;
			V = (value & 0x40) != 0;
			N = (value & 0x80) != 0;
		}
	}

	[Inline] uint8 PCH => (uint8)(PC >> 8);
	[Inline] uint8 PCL => (uint8)PC;
	[Inline] void SetPCH(uint8 v) { PC = (uint16)((PC & 0x00ff) | ((uint16)v << 8)); }
	[Inline] void SetPCL(uint8 v) { PC = (uint16)((PC & 0xff00) | v); }

	protected abstract uint8 Read(uint16 addr);
	protected abstract void Write(uint16 addr, uint8 data);

	protected virtual void LastCycle() {}
	protected virtual void CancelNmi() {}
	protected virtual void DelayIrq() {}
	protected virtual bool IrqPending() => false;
	protected virtual void Nmi(ref uint16 vector) {}

	public void PowerCore()
	{
		A = 0; X = 0; Y = 0; S = 0;
		P = 0x04;
		MDR = 0;
	}

	// ---- memory.cpp -------------------------------------------------------------------------

	protected void Idle() { Read(PC); }
	protected void IdleZeroPage(uint8 addr) { Read(addr); }

	protected void IdlePageCrossed(uint16 x, uint16 y)
	{
		if ((x >> 8) == (y >> 8)) return;
		Read((uint16)((x & 0xff00) | (y & 0x00ff)));
	}

	protected void IdlePageAlways(uint16 x, uint16 y)
	{
		Read((uint16)((x & 0xff00) | (y & 0x00ff)));
	}

	protected uint8 Opcode() { uint16 a = PC; PC++; return Read(a); }
	protected uint8 Operand() { uint16 a = PC; PC++; return Read(a); }
	protected uint8 Load(uint8 addr) => Read(addr);
	protected void Store(uint8 addr, uint8 data) { Write(addr, data); }

	protected void Push(uint8 data)
	{
		Write((uint16)(0x0100 | S), data);
		S--;
	}

	protected uint8 Pull()
	{
		S++;
		return Read((uint16)(0x0100 | S));
	}

	// ---- addresses.cpp ----------------------------------------------------------------------

	uint16 Address(Addr mode)
	{
		switch (mode)
		{
		case .Absolute:
			{
				uint16 absolute = Operand();
				absolute |= (uint16)((uint16)Operand() << 8);
				return absolute;
			}
		case .AbsoluteJMP:
			{
				uint16 absolute = Operand();
				// JMP Indirect last cycle
				LastCycle();
				absolute |= (uint16)((uint16)Operand() << 8);
				return absolute;
			}
		case .AbsoluteXRead:
			{
				uint16 absolute = Operand();
				absolute |= (uint16)((uint16)Operand() << 8);
				IdlePageCrossed(absolute, (uint16)(absolute + X));
				return (uint16)(absolute + X);
			}
		case .AbsoluteXWrite:
			{
				uint16 absolute = Operand();
				absolute |= (uint16)((uint16)Operand() << 8);
				IdlePageAlways(absolute, (uint16)(absolute + X));
				return (uint16)(absolute + X);
			}
		case .AbsoluteYRead:
			{
				uint16 absolute = Operand();
				absolute |= (uint16)((uint16)Operand() << 8);
				IdlePageCrossed(absolute, (uint16)(absolute + Y));
				return (uint16)(absolute + Y);
			}
		case .AbsoluteYWrite:
			{
				uint16 absolute = Operand();
				absolute |= (uint16)((uint16)Operand() << 8);
				IdlePageAlways(absolute, (uint16)(absolute + Y));
				return (uint16)(absolute + Y);
			}
		case .Immediate:
			{
				uint16 a = PC; PC++;
				return a;
			}
		case .Implied:
			return PC;
		case .Indirect:
			{
				uint16 absolute = Operand();
				absolute |= (uint16)((uint16)Operand() << 8);
				uint16 indirect = Read(absolute);
				// absolute.byte(0)++ : increment low byte only (page wrap bug)
				absolute = (uint16)((absolute & 0xff00) | ((absolute + 1) & 0x00ff));
				// JMP Indirect last cycle
				LastCycle();
				indirect |= (uint16)((uint16)Read(absolute) << 8);
				return indirect;
			}
		case .IndirectX:
			{
				uint8 zeroPage = Operand();
				IdleZeroPage(zeroPage);
				uint16 absolute = Load((uint8)(zeroPage + X));
				absolute |= (uint16)((uint16)Load((uint8)(zeroPage + X + 1)) << 8);
				return absolute;
			}
		case .IndirectYRead:
			{
				uint16 zeroPage = Operand();
				uint16 absolute = Load((uint8)(zeroPage + 0));
				absolute |= (uint16)((uint16)Load((uint8)(zeroPage + 1)) << 8);
				IdlePageCrossed(absolute, (uint16)(absolute + Y));
				return (uint16)(absolute + Y);
			}
		case .IndirectYWrite:
			{
				uint8 zeroPage = Operand();
				uint16 absolute = Load((uint8)(zeroPage + 0));
				absolute |= (uint16)((uint16)Load((uint8)(zeroPage + 1)) << 8);
				IdlePageAlways(absolute, (uint16)(absolute + Y));
				return (uint16)(absolute + Y);
			}
		case .Relative:
			{
				uint16 a = PC; PC++;
				return a;
			}
		case .ZeroPage:
			return Operand();
		case .ZeroPageX:
			{
				uint8 zeropage = Operand();
				IdleZeroPage(zeropage);
				zeropage += X;
				return zeropage;
			}
		case .ZeroPageY:
			{
				uint8 zeropage = Operand();
				IdleZeroPage(zeropage);
				zeropage += Y;
				return zeropage;
			}
		}
	}

	// ---- algorithms.cpp ---------------------------------------------------------------------

	[Inline] void SetNZ(uint8 v)
	{
		Z = v == 0;
		N = (v & 0x80) != 0;
	}

	void AlgorithmADC()
	{
		uint8 i = MDR;
		int32 o = (int32)A + i + (C ? 1 : 0);
		if (!BCD || !D)
		{
			C = (o & 0x100) != 0;
			Z = (uint8)o == 0;
			N = (o & 0x80) != 0;
			V = (~(A ^ i) & (A ^ o) & 0x80) != 0;
		}
		else
		{
			Idle();
			Z = (uint8)o == 0;
			o = (A & 0x0f) + (i & 0x0f) + (C ? 1 : 0);
			if (o > 0x09) o += 0x06;
			C = o > 0x0f;
			o = (A & 0xf0) + (i & 0xf0) + (C ? 0x10 : 0) + (o & 0x0f);
			N = (o & 0x80) != 0;
			V = (~(A ^ i) & (A ^ o) & 0x80) != 0;
			if (o > 0x9f) o += 0x60;
			C = o > 0xff;
		}
		A = (uint8)o;
	}

	void AlgorithmSBC()
	{
		uint8 i = (uint8)~MDR;
		int32 o = (int32)A + i + (C ? 1 : 0);
		if (!BCD || !D)
		{
			C = (o & 0x100) != 0;
			Z = (uint8)o == 0;
			N = (o & 0x80) != 0;
			V = (~(A ^ i) & (A ^ o) & 0x80) != 0;
		}
		else
		{
			Idle();
			Z = (uint8)o == 0;
			o = (A & 0x0f) + (i & 0x0f) + (C ? 1 : 0);
			if (o <= 0x0f) o -= 0x06;
			C = o > 0x0f;
			o = (A & 0xf0) + (i & 0xf0) + (C ? 0x10 : 0) + (o & 0x0f);
			N = (o & 0x80) != 0;
			V = (~(A ^ i) & (A ^ o) & 0x80) != 0;
			if (o <= 0xff) o -= 0x60;
			C = o > 0xff;
		}
		A = (uint8)o;
	}

	void AlgorithmBranch(bool take)
	{
		if (!take)
		{
			LastCycle();
			MDR = Read(MAR); // dummy relative read
		}
		else
		{
			bool irq = IrqPending();
			MDR = Read(MAR);
			uint16 newPC = (uint16)(PC + (int32)(int8)MDR);
			bool pageCrossed = (newPC >> 8) != (PC >> 8);

			// idle page crossed without carry
			if (pageCrossed)
			{
				Read((uint16)((PC & 0xff00) | (newPC & 0x00ff)));
				PC = newPC;
				LastCycle();
				Idle();
			}
			else
			{
				// a taken non-page-crossing branch ignores IRQ/NMI during its last clock,
				// so that the next instruction executes before the IRQ
				if (!irq)
					DelayIrq();
				else
					LastCycle();

				PC = newPC;
				// idle page crossed with carry
				Idle();
			}
		}
	}

	void AlgorithmBRK()
	{
		MDR = Read(MAR); // dummy implied read
		PC++;
		Push(PCH);
		Push(PCL);

		uint16 vector = 0xfffe;
		Nmi(ref vector);

		Push((uint8)(P | 0x30));
		I = true;

		SetPCL(Read(vector)); vector++;
		CancelNmi();
		SetPCH(Read(vector)); vector++;
	}

	void AlgorithmCompare(uint8 reg)
	{
		int32 o = (reg - MDR) & 0x1ff; // n9
		C = (o & 0x100) == 0;
		Z = (uint8)o == 0;
		N = (o & 0x80) != 0;
	}

	void AlgorithmJSR()
	{
		uint16 target = Operand();
		MDR = Read((uint16)(0x0100 | S)); // dummy stack read
		Push(PCH);
		Push(PCL);
		LastCycle();
		target |= (uint16)((uint16)Operand() << 8);
		PC = target;
	}

	void Algorithm(Alg alg)
	{
		switch (alg)
		{
		case .ADC: AlgorithmADC();
		case .AND: A &= MDR; SetNZ(A);
		case .ASLA: C = (A & 0x80) != 0; A <<= 1; SetNZ(A);
		case .ASLM: C = (MDR & 0x80) != 0; MDR <<= 1; SetNZ(MDR);
		case .BCC: AlgorithmBranch(!C);
		case .BCS: AlgorithmBranch(C);
		case .BEQ: AlgorithmBranch(Z);
		case .BIT:
			Z = (A & MDR) == 0;
			V = (MDR & 0x40) != 0;
			N = (MDR & 0x80) != 0;
		case .BMI: AlgorithmBranch(N);
		case .BNE: AlgorithmBranch(!Z);
		case .BPL: AlgorithmBranch(!N);
		case .BRK: AlgorithmBRK();
		case .BVC: AlgorithmBranch(!V);
		case .BVS: AlgorithmBranch(V);
		case .CLC: C = false;
		case .CLD: D = false;
		case .CLI: I = false;
		case .CLV: V = false;
		case .CMP: AlgorithmCompare(A);
		case .CPX: AlgorithmCompare(X);
		case .CPY: AlgorithmCompare(Y);
		case .DEC: MDR--; SetNZ(MDR);
		case .DEX: X--; SetNZ(X);
		case .DEY: Y--; SetNZ(Y);
		case .EOR: A ^= MDR; SetNZ(A);
		case .INC: MDR++; SetNZ(MDR);
		case .INX: X++; SetNZ(X);
		case .INY: Y++; SetNZ(Y);
		case .JMP: PC = MAR;
		case .JSR: AlgorithmJSR();
		case .LDA: A = MDR; SetNZ(A);
		case .LDX: X = MDR; SetNZ(X);
		case .LDY: Y = MDR; SetNZ(Y);
		case .LSRA: C = (A & 1) != 0; A >>= 1; SetNZ(A);
		case .LSRM: C = (MDR & 1) != 0; MDR >>= 1; SetNZ(MDR);
		case .NOP: {}
		case .ORA: A |= MDR; SetNZ(A);
		case .PHA:
			Read(MAR); // dummy implied read
			LastCycle();
			Push(A);
		case .PHP:
			MDR = Read(MAR); // dummy implied read
			LastCycle();
			Push((uint8)(P | 0x30));
		case .PLA:
			MDR = Read(MAR);                    // dummy implied read
			MDR = Read((uint16)(0x0100 | S));   // dummy stack read
			LastCycle();
			A = Pull();
			SetNZ(A);
		case .PLP:
			MDR = Read(MAR);                    // dummy implied read
			MDR = Read((uint16)(0x0100 | S));   // dummy stack read
			LastCycle();
			P = Pull();
		case .ROLA:
			{
				bool c = C;
				C = (A & 0x80) != 0;
				A = (uint8)((A << 1) | (c ? 1 : 0));
				SetNZ(A);
			}
		case .ROLM:
			{
				bool c = C;
				C = (MDR & 0x80) != 0;
				MDR = (uint8)((MDR << 1) | (c ? 1 : 0));
				SetNZ(MDR);
			}
		case .RORA:
			{
				bool c = C;
				C = (A & 1) != 0;
				A = (uint8)((A >> 1) | (c ? 0x80 : 0));
				SetNZ(A);
			}
		case .RORM:
			{
				bool c = C;
				C = (MDR & 1) != 0;
				MDR = (uint8)((MDR >> 1) | (c ? 0x80 : 0));
				SetNZ(MDR);
			}
		case .RTI:
			MDR = Read(MAR);                    // dummy implied read
			MDR = Read((uint16)(0x0100 | S));   // dummy stack read
			P = Pull();
			SetPCL(Pull());
			LastCycle();
			SetPCH(Pull());
		case .RTS:
			MDR = Read(MAR);                    // dummy implied read
			MDR = Read((uint16)(0x0100 | S));   // dummy stack read
			SetPCL(Pull());
			SetPCH(Pull());
			LastCycle();
			Idle();
			PC++;
		case .SBC: AlgorithmSBC();
		case .SEC: C = true;
		case .SED: D = true;
		case .SEI: I = true;
		case .STA: MDR = A;
		case .STX: MDR = X;
		case .STY: MDR = Y;
		case .TAX: X = A; SetNZ(X);
		case .TAY: Y = A; SetNZ(Y);
		case .TSX: X = S; SetNZ(X);
		case .TXA: A = X; SetNZ(A);
		case .TXS: S = X;
		case .TYA: A = Y; SetNZ(A);

		// ---- unofficial algorithms ----
		case .AAC:
			A &= MDR;
			C = (A & 0x80) != 0;
			SetNZ(A);
		case .AAX: MDR = A & X;
		// Highly unstable (see ares comments); kept identical.
		case .ANE:
			A = (uint8)((A | 0xff) & X & MDR);
			SetNZ(A);
		case .ARR:
			A = (uint8)(((A & MDR) >> 1) | (C ? 0x80 : 0));
			C = (A & 0x40) != 0;
			Z = A == 0;
			N = (A & 0x80) != 0;
			V = C != ((A & 0x20) != 0);
		case .ASR:
			A &= MDR;
			C = (A & 1) != 0;
			A >>= 1;
			SetNZ(A);
		case .ATX:
			A = (uint8)((A | 0xff) & MDR);
			X = A;
			SetNZ(A);
		case .AXS:
			{
				X &= A;
				int32 o = (X - MDR) & 0x1ff; // n9
				C = (o & 0x100) == 0;
				X = (uint8)o;
				SetNZ(X);
			}
		case .DCP:
			MDR--;
			AlgorithmCompare(A);
		case .ISC:
			MDR++;
			AlgorithmSBC();
		case .LAS:
			A = (uint8)(MDR & S);
			X = A;
			S = A;
			SetNZ(A);
		case .LAX:
			A = MDR;
			X = MDR;
			SetNZ(A);
		case .RLA:
			{
				bool c = C;
				C = (MDR & 0x80) != 0;
				MDR = (uint8)((MDR << 1) | (c ? 1 : 0));
				A &= MDR;
				SetNZ(A);
			}
		case .RRA:
			{
				bool c = C;
				C = (MDR & 1) != 0;
				MDR = (uint8)((MDR >> 1) | (c ? 0x80 : 0));
				AlgorithmADC();
			}
		case .SLO:
			C = (MDR & 0x80) != 0;
			MDR <<= 1;
			A |= MDR;
			SetNZ(A);
		case .SRE:
			C = (MDR & 1) != 0;
			MDR >>= 1;
			A ^= MDR;
			SetNZ(A);
		case .SXA:
			MAR = (uint16)(((X & ((MAR >> 8) + 1)) << 8) | (MAR & 0xff));
			MDR = (uint8)(MAR >> 8);
		case .SYA:
			MAR = (uint16)(((Y & ((MAR >> 8) + 1)) << 8) | (MAR & 0xff));
			MDR = (uint8)(MAR >> 8);
		case .TAS:
			S = A & X;
			MDR = (uint8)(A & X & (((MAR - Y) >> 8) + 1));
		// Freezes the CPU: trapped in T1 phase until reset.
		case .JAM: PC--;
		}
	}

	// ---- instruction.cpp / instructions.cpp -------------------------------------------------

	public void Interrupt()
	{
		Idle();
		Idle();
		Push(PCH);
		Push(PCL);
		uint16 vector = 0xfffe;
		Nmi(ref vector);
		Push((uint8)(P | 0x20));
		I = true;
		SetPCL(Read(vector)); vector++;
		LastCycle();
		SetPCH(Read(vector)); vector++;
	}

	public void Reset()
	{
		Idle();
		Idle();
		Read((uint16)(0x0100 | S)); S--; // Dummy push (PCH)
		Read((uint16)(0x0100 | S)); S--; // Dummy push (PCL)
		uint16 vector = 0xfffc;
		Read((uint16)(0x0100 | S)); S--; // Dummy push (P)
		I = true;
		SetPCL(Read(vector)); vector++;
		LastCycle();
		SetPCH(Read(vector)); vector++;
	}

	void InstructionNone(Addr mode, Alg alg)
	{
		MAR = Address(mode);
		Algorithm(alg);
	}

	void InstructionLoad(Addr mode, Alg alg)
	{
		MAR = Address(mode);
		LastCycle();
		MDR = Read(MAR);
		Algorithm(alg);
	}

	void InstructionStore(Addr mode, Alg alg)
	{
		MAR = Address(mode);
		Algorithm(alg);
		LastCycle();
		Write(MAR, MDR);
	}

	void InstructionModify(Addr mode, Alg alg)
	{
		MAR = Address(mode);
		MDR = Read(MAR);
		Write(MAR, MDR); // dummy write
		Algorithm(alg);
		LastCycle();
		Write(MAR, MDR);
	}

	public void Instruction()
	{
		switch (Opcode())
		{
		case 0x00: InstructionNone(.Implied, .BRK);
		case 0x01: InstructionLoad(.IndirectX, .ORA);
		case 0x02: InstructionNone(.Implied, .JAM);
		case 0x03: InstructionModify(.IndirectX, .SLO);
		case 0x04: InstructionLoad(.ZeroPage, .NOP);
		case 0x05: InstructionLoad(.ZeroPage, .ORA);
		case 0x06: InstructionModify(.ZeroPage, .ASLM);
		case 0x07: InstructionModify(.ZeroPage, .SLO);
		case 0x08: InstructionNone(.Implied, .PHP);
		case 0x09: InstructionLoad(.Immediate, .ORA);
		case 0x0a: InstructionLoad(.Implied, .ASLA);
		case 0x0b: InstructionLoad(.Immediate, .AAC);
		case 0x0c: InstructionLoad(.Absolute, .NOP);
		case 0x0d: InstructionLoad(.Absolute, .ORA);
		case 0x0e: InstructionModify(.Absolute, .ASLM);
		case 0x0f: InstructionModify(.Absolute, .SLO);
		case 0x10: InstructionNone(.Relative, .BPL);
		case 0x11: InstructionLoad(.IndirectYRead, .ORA);
		case 0x12: InstructionNone(.Implied, .JAM);
		case 0x13: InstructionModify(.IndirectYWrite, .SLO);
		case 0x14: InstructionLoad(.ZeroPageX, .NOP);
		case 0x15: InstructionLoad(.ZeroPageX, .ORA);
		case 0x16: InstructionModify(.ZeroPageX, .ASLM);
		case 0x17: InstructionModify(.ZeroPageX, .SLO);
		case 0x18: InstructionLoad(.Implied, .CLC);
		case 0x19: InstructionLoad(.AbsoluteYRead, .ORA);
		case 0x1a: InstructionLoad(.Implied, .NOP);
		case 0x1b: InstructionModify(.AbsoluteYWrite, .SLO);
		case 0x1c: InstructionLoad(.AbsoluteXRead, .NOP);
		case 0x1d: InstructionLoad(.AbsoluteXRead, .ORA);
		case 0x1e: InstructionModify(.AbsoluteXWrite, .ASLM);
		case 0x1f: InstructionModify(.AbsoluteXWrite, .SLO);
		case 0x20: InstructionNone(.Implied, .JSR);
		case 0x21: InstructionLoad(.IndirectX, .AND);
		case 0x22: InstructionNone(.Implied, .JAM);
		case 0x23: InstructionModify(.IndirectX, .RLA);
		case 0x24: InstructionLoad(.ZeroPage, .BIT);
		case 0x25: InstructionLoad(.ZeroPage, .AND);
		case 0x26: InstructionModify(.ZeroPage, .ROLM);
		case 0x27: InstructionModify(.ZeroPage, .RLA);
		case 0x28: InstructionNone(.Implied, .PLP);
		case 0x29: InstructionLoad(.Immediate, .AND);
		case 0x2a: InstructionLoad(.Implied, .ROLA);
		case 0x2b: InstructionLoad(.Immediate, .AAC);
		case 0x2c: InstructionLoad(.Absolute, .BIT);
		case 0x2d: InstructionLoad(.Absolute, .AND);
		case 0x2e: InstructionModify(.Absolute, .ROLM);
		case 0x2f: InstructionModify(.Absolute, .RLA);
		case 0x30: InstructionNone(.Relative, .BMI);
		case 0x31: InstructionLoad(.IndirectYRead, .AND);
		case 0x32: InstructionNone(.Implied, .JAM);
		case 0x33: InstructionModify(.IndirectYWrite, .RLA);
		case 0x34: InstructionLoad(.ZeroPageX, .NOP);
		case 0x35: InstructionLoad(.ZeroPageX, .AND);
		case 0x36: InstructionModify(.ZeroPageX, .ROLM);
		case 0x37: InstructionModify(.ZeroPageX, .RLA);
		case 0x38: InstructionLoad(.Implied, .SEC);
		case 0x39: InstructionLoad(.AbsoluteYRead, .AND);
		case 0x3a: InstructionLoad(.Implied, .NOP);
		case 0x3b: InstructionModify(.AbsoluteYWrite, .RLA);
		case 0x3c: InstructionLoad(.AbsoluteXRead, .NOP);
		case 0x3d: InstructionLoad(.AbsoluteXRead, .AND);
		case 0x3e: InstructionModify(.AbsoluteXWrite, .ROLM);
		case 0x3f: InstructionModify(.AbsoluteXWrite, .RLA);
		case 0x40: InstructionNone(.Implied, .RTI);
		case 0x41: InstructionLoad(.IndirectX, .EOR);
		case 0x42: InstructionNone(.Implied, .JAM);
		case 0x43: InstructionModify(.IndirectX, .SRE);
		case 0x44: InstructionLoad(.ZeroPage, .NOP);
		case 0x45: InstructionLoad(.ZeroPage, .EOR);
		case 0x46: InstructionModify(.ZeroPage, .LSRM);
		case 0x47: InstructionModify(.ZeroPage, .SRE);
		case 0x48: InstructionNone(.Implied, .PHA);
		case 0x49: InstructionLoad(.Immediate, .EOR);
		case 0x4a: InstructionLoad(.Implied, .LSRA);
		case 0x4b: InstructionLoad(.Immediate, .ASR);
		case 0x4c: InstructionNone(.AbsoluteJMP, .JMP);
		case 0x4d: InstructionLoad(.Absolute, .EOR);
		case 0x4e: InstructionModify(.Absolute, .LSRM);
		case 0x4f: InstructionModify(.Absolute, .SRE);
		case 0x50: InstructionNone(.Relative, .BVC);
		case 0x51: InstructionLoad(.IndirectYRead, .EOR);
		case 0x52: InstructionNone(.Implied, .JAM);
		case 0x53: InstructionModify(.IndirectYWrite, .SRE);
		case 0x54: InstructionLoad(.ZeroPageX, .NOP);
		case 0x55: InstructionLoad(.ZeroPageX, .EOR);
		case 0x56: InstructionModify(.ZeroPageX, .LSRM);
		case 0x57: InstructionModify(.ZeroPageX, .SRE);
		case 0x58: InstructionLoad(.Implied, .CLI);
		case 0x59: InstructionLoad(.AbsoluteYRead, .EOR);
		case 0x5a: InstructionLoad(.Implied, .NOP);
		case 0x5b: InstructionModify(.AbsoluteYWrite, .SRE);
		case 0x5c: InstructionLoad(.AbsoluteXRead, .NOP);
		case 0x5d: InstructionLoad(.AbsoluteXRead, .EOR);
		case 0x5e: InstructionModify(.AbsoluteXWrite, .LSRM);
		case 0x5f: InstructionModify(.AbsoluteXWrite, .SRE);
		case 0x60: InstructionNone(.Implied, .RTS);
		case 0x61: InstructionLoad(.IndirectX, .ADC);
		case 0x62: InstructionNone(.Implied, .JAM);
		case 0x63: InstructionModify(.IndirectX, .RRA);
		case 0x64: InstructionLoad(.ZeroPage, .NOP);
		case 0x65: InstructionLoad(.ZeroPage, .ADC);
		case 0x66: InstructionModify(.ZeroPage, .RORM);
		case 0x67: InstructionModify(.ZeroPage, .RRA);
		case 0x68: InstructionNone(.Implied, .PLA);
		case 0x69: InstructionLoad(.Immediate, .ADC);
		case 0x6a: InstructionLoad(.Implied, .RORA);
		case 0x6b: InstructionLoad(.Immediate, .ARR);
		case 0x6c: InstructionNone(.Indirect, .JMP);
		case 0x6d: InstructionLoad(.Absolute, .ADC);
		case 0x6e: InstructionModify(.Absolute, .RORM);
		case 0x6f: InstructionModify(.Absolute, .RRA);
		case 0x70: InstructionNone(.Relative, .BVS);
		case 0x71: InstructionLoad(.IndirectYRead, .ADC);
		case 0x72: InstructionNone(.Implied, .JAM);
		case 0x73: InstructionModify(.IndirectYWrite, .RRA);
		case 0x74: InstructionLoad(.ZeroPageX, .NOP);
		case 0x75: InstructionLoad(.ZeroPageX, .ADC);
		case 0x76: InstructionModify(.ZeroPageX, .RORM);
		case 0x77: InstructionModify(.ZeroPageX, .RRA);
		case 0x78: InstructionLoad(.Implied, .SEI);
		case 0x79: InstructionLoad(.AbsoluteYRead, .ADC);
		case 0x7a: InstructionLoad(.Implied, .NOP);
		case 0x7b: InstructionModify(.AbsoluteYWrite, .RRA);
		case 0x7c: InstructionLoad(.AbsoluteXRead, .NOP);
		case 0x7d: InstructionLoad(.AbsoluteXRead, .ADC);
		case 0x7e: InstructionModify(.AbsoluteXWrite, .RORM);
		case 0x7f: InstructionModify(.AbsoluteXWrite, .RRA);
		case 0x80: InstructionLoad(.Immediate, .NOP);
		case 0x81: InstructionStore(.IndirectX, .STA);
		case 0x82: InstructionLoad(.Immediate, .NOP);
		case 0x83: InstructionStore(.IndirectX, .AAX);
		case 0x84: InstructionStore(.ZeroPage, .STY);
		case 0x85: InstructionStore(.ZeroPage, .STA);
		case 0x86: InstructionStore(.ZeroPage, .STX);
		case 0x87: InstructionStore(.ZeroPage, .AAX);
		case 0x88: InstructionLoad(.Implied, .DEY);
		case 0x89: InstructionLoad(.Immediate, .NOP);
		case 0x8a: InstructionLoad(.Implied, .TXA);
		case 0x8b: InstructionLoad(.Immediate, .ANE);
		case 0x8c: InstructionStore(.Absolute, .STY);
		case 0x8d: InstructionStore(.Absolute, .STA);
		case 0x8e: InstructionStore(.Absolute, .STX);
		case 0x8f: InstructionStore(.Absolute, .AAX);
		case 0x90: InstructionNone(.Relative, .BCC);
		case 0x91: InstructionStore(.IndirectYWrite, .STA);
		case 0x92: InstructionNone(.Implied, .JAM);
		case 0x93: InstructionStore(.IndirectYWrite, .AAX);
		case 0x94: InstructionStore(.ZeroPageX, .STY);
		case 0x95: InstructionStore(.ZeroPageX, .STA);
		case 0x96: InstructionStore(.ZeroPageY, .STX);
		case 0x97: InstructionStore(.ZeroPageY, .AAX);
		case 0x98: InstructionLoad(.Implied, .TYA);
		case 0x99: InstructionStore(.AbsoluteYWrite, .STA);
		case 0x9a: InstructionLoad(.Implied, .TXS);
		case 0x9b: InstructionStore(.AbsoluteYWrite, .TAS);
		case 0x9c: InstructionStore(.AbsoluteXWrite, .SYA);
		case 0x9d: InstructionStore(.AbsoluteXWrite, .STA);
		case 0x9e: InstructionStore(.AbsoluteYWrite, .SXA);
		case 0x9f: InstructionStore(.AbsoluteYWrite, .AAX);
		case 0xa0: InstructionLoad(.Immediate, .LDY);
		case 0xa1: InstructionLoad(.IndirectX, .LDA);
		case 0xa2: InstructionLoad(.Immediate, .LDX);
		case 0xa3: InstructionLoad(.IndirectX, .LAX);
		case 0xa4: InstructionLoad(.ZeroPage, .LDY);
		case 0xa5: InstructionLoad(.ZeroPage, .LDA);
		case 0xa6: InstructionLoad(.ZeroPage, .LDX);
		case 0xa7: InstructionLoad(.ZeroPage, .LAX);
		case 0xa8: InstructionLoad(.Implied, .TAY);
		case 0xa9: InstructionLoad(.Immediate, .LDA);
		case 0xaa: InstructionLoad(.Implied, .TAX);
		case 0xab: InstructionLoad(.Immediate, .ATX);
		case 0xac: InstructionLoad(.Absolute, .LDY);
		case 0xad: InstructionLoad(.Absolute, .LDA);
		case 0xae: InstructionLoad(.Absolute, .LDX);
		case 0xaf: InstructionLoad(.Absolute, .LAX);
		case 0xb0: InstructionNone(.Relative, .BCS);
		case 0xb1: InstructionLoad(.IndirectYRead, .LDA);
		case 0xb2: InstructionNone(.Implied, .JAM);
		case 0xb3: InstructionLoad(.IndirectYRead, .LAX);
		case 0xb4: InstructionLoad(.ZeroPageX, .LDY);
		case 0xb5: InstructionLoad(.ZeroPageX, .LDA);
		case 0xb6: InstructionLoad(.ZeroPageY, .LDX);
		case 0xb7: InstructionLoad(.ZeroPageY, .LAX);
		case 0xb8: InstructionLoad(.Implied, .CLV);
		case 0xb9: InstructionLoad(.AbsoluteYRead, .LDA);
		case 0xba: InstructionLoad(.Implied, .TSX);
		case 0xbb: InstructionLoad(.AbsoluteYRead, .LAS);
		case 0xbc: InstructionLoad(.AbsoluteXRead, .LDY);
		case 0xbd: InstructionLoad(.AbsoluteXRead, .LDA);
		case 0xbe: InstructionLoad(.AbsoluteYRead, .LDX);
		case 0xbf: InstructionLoad(.AbsoluteYRead, .LAX);
		case 0xc0: InstructionLoad(.Immediate, .CPY);
		case 0xc1: InstructionLoad(.IndirectX, .CMP);
		case 0xc2: InstructionLoad(.Immediate, .NOP);
		case 0xc3: InstructionModify(.IndirectX, .DCP);
		case 0xc4: InstructionLoad(.ZeroPage, .CPY);
		case 0xc5: InstructionLoad(.ZeroPage, .CMP);
		case 0xc6: InstructionModify(.ZeroPage, .DEC);
		case 0xc7: InstructionModify(.ZeroPage, .DCP);
		case 0xc8: InstructionLoad(.Implied, .INY);
		case 0xc9: InstructionLoad(.Immediate, .CMP);
		case 0xca: InstructionLoad(.Implied, .DEX);
		case 0xcb: InstructionLoad(.Immediate, .AXS);
		case 0xcc: InstructionLoad(.Absolute, .CPY);
		case 0xcd: InstructionLoad(.Absolute, .CMP);
		case 0xce: InstructionModify(.Absolute, .DEC);
		case 0xcf: InstructionModify(.Absolute, .DCP);
		case 0xd0: InstructionNone(.Relative, .BNE);
		case 0xd1: InstructionLoad(.IndirectYRead, .CMP);
		case 0xd2: InstructionNone(.Implied, .JAM);
		case 0xd3: InstructionModify(.IndirectYWrite, .DCP);
		case 0xd4: InstructionLoad(.ZeroPageX, .NOP);
		case 0xd5: InstructionLoad(.ZeroPageX, .CMP);
		case 0xd6: InstructionModify(.ZeroPageX, .DEC);
		case 0xd7: InstructionModify(.ZeroPageX, .DCP);
		case 0xd8: InstructionLoad(.Implied, .CLD);
		case 0xd9: InstructionLoad(.AbsoluteYRead, .CMP);
		case 0xda: InstructionLoad(.Implied, .NOP);
		case 0xdb: InstructionModify(.AbsoluteYWrite, .DCP);
		case 0xdc: InstructionLoad(.AbsoluteXRead, .NOP);
		case 0xdd: InstructionLoad(.AbsoluteXRead, .CMP);
		case 0xde: InstructionModify(.AbsoluteXWrite, .DEC);
		case 0xdf: InstructionModify(.AbsoluteXWrite, .DCP);
		case 0xe0: InstructionLoad(.Immediate, .CPX);
		case 0xe1: InstructionLoad(.IndirectX, .SBC);
		case 0xe2: InstructionLoad(.Immediate, .NOP);
		case 0xe3: InstructionModify(.IndirectX, .ISC);
		case 0xe4: InstructionLoad(.ZeroPage, .CPX);
		case 0xe5: InstructionLoad(.ZeroPage, .SBC);
		case 0xe6: InstructionModify(.ZeroPage, .INC);
		case 0xe7: InstructionModify(.ZeroPage, .ISC);
		case 0xe8: InstructionLoad(.Implied, .INX);
		case 0xe9: InstructionLoad(.Immediate, .SBC);
		case 0xea: InstructionLoad(.Implied, .NOP);
		case 0xeb: InstructionLoad(.Immediate, .SBC);
		case 0xec: InstructionLoad(.Absolute, .CPX);
		case 0xed: InstructionLoad(.Absolute, .SBC);
		case 0xee: InstructionModify(.Absolute, .INC);
		case 0xef: InstructionModify(.Absolute, .ISC);
		case 0xf0: InstructionNone(.Relative, .BEQ);
		case 0xf1: InstructionLoad(.IndirectYRead, .SBC);
		case 0xf2: InstructionNone(.Implied, .JAM);
		case 0xf3: InstructionModify(.IndirectYWrite, .ISC);
		case 0xf4: InstructionLoad(.ZeroPageX, .NOP);
		case 0xf5: InstructionLoad(.ZeroPageX, .SBC);
		case 0xf6: InstructionModify(.ZeroPageX, .INC);
		case 0xf7: InstructionModify(.ZeroPageX, .ISC);
		case 0xf8: InstructionLoad(.Implied, .SED);
		case 0xf9: InstructionLoad(.AbsoluteYRead, .SBC);
		case 0xfa: InstructionLoad(.Implied, .NOP);
		case 0xfb: InstructionModify(.AbsoluteYWrite, .ISC);
		case 0xfc: InstructionLoad(.AbsoluteXRead, .NOP);
		case 0xfd: InstructionLoad(.AbsoluteXRead, .SBC);
		case 0xfe: InstructionModify(.AbsoluteXWrite, .INC);
		case 0xff: InstructionModify(.AbsoluteXWrite, .ISC);
		}
	}
}
