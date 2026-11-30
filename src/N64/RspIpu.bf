// Ported from ares (ISC license), ares/n64/rsp/{interpreter.cpp,interpreter-ipu.cpp,interpreter-scc.cpp}: scalar unit,
// COP0 register access and the opcode dispatch. DMEM accessors follow Memory::Writable (aligned) and readUnaligned/writeUnaligned
// (byte-wise with 12-bit wrap).
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.N64;

extension Rsp
{
	// ---- DMEM access (address masked to 12 bits) ----
	[DisableChecks, Inline] uint32 DmRead8(uint32 a) => mDm[a & 0xfff];
	[DisableChecks, Inline] void DmWrite8(uint32 a, uint32 v) { mDm[a & 0xfff] = (uint8)v; }

	[DisableChecks, Inline] uint32 DmReadHalfU(uint32 a) => ((uint32)mDm[a & 0xfff] << 8) | mDm[(a + 1) & 0xfff];
	[DisableChecks, Inline] void DmWriteHalfU(uint32 a, uint32 v)
	{
		mDm[a & 0xfff] = (uint8)(v >> 8);
		mDm[(a + 1) & 0xfff] = (uint8)v;
	}

	[DisableChecks, Inline] uint32 DmReadWordU(uint32 a)
	{
		let p = mDm + (a & 0xfff);
		if ((a & 0xfff) <= 0xffc)
			return ((uint32)p[0] << 24) | ((uint32)p[1] << 16) | ((uint32)p[2] << 8) | p[3];
		return (DmReadHalfU(a) << 16) | DmReadHalfU(a + 2);
	}
	[DisableChecks, Inline] void DmWriteWordU(uint32 a, uint32 v)
	{
		if ((a & 0xfff) <= 0xffc)
		{
			let p = mDm + (a & 0xfff);
			p[0] = (uint8)(v >> 24); p[1] = (uint8)(v >> 16); p[2] = (uint8)(v >> 8); p[3] = (uint8)v;
			return;
		}
		DmWriteHalfU(a, v >> 16);
		DmWriteHalfU(a + 2, v);
	}

	// RSP::interpreterEXECUTE (+ SPECIAL, REGIMM, SCC)
	[DisableChecks] void Execute()
	{
		let op = mOp;
		let rsn = (op >> 21) & 31;
		let rtn = (op >> 16) & 31;
		let rdn = (op >> 11) & 31;
		let imm = (int32)(int16)op;     // IMMi16
		let immu = op & 0xffff;         // IMMu16
		let pc = mPc;
		uint32* r = &mR[0];

		switch (op >> 26)
		{
		case 0x00: // SPECIAL
			ExecSpecial(op);
		case 0x01: // REGIMM
			switch ((op >> 16) & 0x1f)
			{
			case 0x00: // BLTZ
				if ((int32)r[rsn] < 0) BranchTake(pc + 4 + (uint32)(imm << 2));
			case 0x01: // BGEZ
				if ((int32)r[rsn] >= 0) BranchTake(pc + 4 + (uint32)(imm << 2));
			case 0x10: // BLTZAL
				if ((int32)r[rsn] < 0) BranchTake(pc + 4 + (uint32)(imm << 2));
				r[31] = (pc + 8) & 0xfff;
			case 0x11: // BGEZAL
				if ((int32)r[rsn] >= 0) BranchTake(pc + 4 + (uint32)(imm << 2));
				r[31] = (pc + 8) & 0xfff;
			default: Invalid();
			}
		case 0x02: BranchTake((op & 0x03ff'ffff) << 2); // J
		case 0x03: // JAL
			r[31] = (pc + 8) & 0xfff;
			BranchTake((op & 0x03ff'ffff) << 2);
		case 0x04: if (r[rsn] == r[rtn]) BranchTake(pc + 4 + (uint32)(imm << 2)); // BEQ
		case 0x05: if (r[rsn] != r[rtn]) BranchTake(pc + 4 + (uint32)(imm << 2)); // BNE
		case 0x06: if ((int32)r[rsn] <= 0) BranchTake(pc + 4 + (uint32)(imm << 2)); // BLEZ
		case 0x07: if ((int32)r[rsn] > 0) BranchTake(pc + 4 + (uint32)(imm << 2)); // BGTZ
		case 0x08, 0x09: r[rtn] = r[rsn] + (uint32)imm; // ADDI ADDIU
		case 0x0a: r[rtn] = (int32)r[rsn] < imm ? 1 : 0; // SLTI
		case 0x0b: r[rtn] = r[rsn] < (uint32)imm ? 1 : 0; // SLTIU (imm sign-extended)
		case 0x0c: r[rtn] = r[rsn] & immu; // ANDI
		case 0x0d: r[rtn] = r[rsn] | immu; // ORI
		case 0x0e: r[rtn] = r[rsn] ^ immu; // XORI
		case 0x0f: r[rtn] = immu << 16; // LUI
		case 0x10: ExecScc(op); // SCC (COP0)
		case 0x12: ExecVu(op);  // VU (COP2)
		case 0x20: r[rtn] = (uint32)(int32)(int8)DmRead8(r[rsn] + (uint32)imm); // LB
		case 0x21: r[rtn] = (uint32)(int32)(int16)DmReadHalfU(r[rsn] + (uint32)imm); // LH
		case 0x23: r[rtn] = DmReadWordU(r[rsn] + (uint32)imm); // LW
		case 0x24: r[rtn] = DmRead8(r[rsn] + (uint32)imm); // LBU
		case 0x25: r[rtn] = DmReadHalfU(r[rsn] + (uint32)imm) & 0xffff; // LHU
		case 0x27: r[rtn] = DmReadWordU(r[rsn] + (uint32)imm); // LWU
		case 0x28: DmWrite8(r[rsn] + (uint32)imm, r[rtn]); // SB
		case 0x29: DmWriteHalfU(r[rsn] + (uint32)imm, r[rtn]); // SH
		case 0x2b: DmWriteWordU(r[rsn] + (uint32)imm, r[rtn]); // SW
		case 0x32: ExecLwc2(op);
		case 0x3a: ExecSwc2(op);
		default: Invalid();
		}
	}

	[DisableChecks] void Invalid()
	{
		if (mInvalidCount == 0) { mInvalidFirstPc = mPc; mInvalidFirstOp = mOp; }
		mInvalidCount++;
	}

	[DisableChecks, Inline] void BranchTake(uint32 address)
	{
		mBrNextPc = address & 0xfff;
		mBrNState |= BrDelaySlot | BrEndBlock;
	}

	// RSP::interpreterSPECIAL
	[DisableChecks] void ExecSpecial(uint32 op)
	{
		let rsn = (op >> 21) & 31;
		let rtn = (op >> 16) & 31;
		let rdn = (op >> 11) & 31;
		let sa = (op >> 6) & 31;
		uint32* r = &mR[0];
		let pc = mPc;

		switch (op & 0x3f)
		{
		case 0x00: r[rdn] = r[rtn] << (int)sa; // SLL
		case 0x02: r[rdn] = r[rtn] >> (int)sa; // SRL
		case 0x03: r[rdn] = (uint32)((int32)r[rtn] >> (int)sa); // SRA
		case 0x04: r[rdn] = r[rtn] << (int)(r[rsn] & 31); // SLLV
		case 0x06: r[rdn] = r[rtn] >> (int)(r[rsn] & 31); // SRLV
		case 0x07: r[rdn] = (uint32)((int32)r[rtn] >> (int)(r[rsn] & 31)); // SRAV
		case 0x08: BranchTake(r[rsn]); // JR
		case 0x09: // JALR
			BranchTake(r[rsn]);
			r[rdn] = (pc + 8) & 0xfff;
		case 0x0d: // BREAK
			mHalted = true;
			mBroken = true;
			mBreakCount++;
			if (mInterruptOnBreak) mSys.mMi.Raise(.SP);
		case 0x20, 0x21: r[rdn] = r[rsn] + r[rtn]; // ADD ADDU
		case 0x22, 0x23: r[rdn] = r[rsn] - r[rtn]; // SUB SUBU
		case 0x24: r[rdn] = r[rsn] & r[rtn]; // AND
		case 0x25: r[rdn] = r[rsn] | r[rtn]; // OR
		case 0x26: r[rdn] = r[rsn] ^ r[rtn]; // XOR
		case 0x27: r[rdn] = ~(r[rsn] | r[rtn]); // NOR
		case 0x2a: r[rdn] = (int32)r[rsn] < (int32)r[rtn] ? 1 : 0; // SLT
		case 0x2b: r[rdn] = r[rsn] < r[rtn] ? 1 : 0; // SLTU
		default: // SPECIAL_INVALID(rd, rt, rs) -> SRLV(rd, rs, rs)
			mSpecialInvalidCount++;
			r[rdn] = r[rsn] >> (int)(r[rsn] & 31);
		}
	}

	// RSP::interpreterSCC
	[DisableChecks] void ExecScc(uint32 op)
	{
		let rtn = (op >> 16) & 31;
		let rdn = (op >> 11) & 31;

		switch ((op >> 21) & 0x1f)
		{
		case 0x00: // MFC0
			{
				uint32 data = 0;
				if ((rdn & 8) == 0) data = IoReadFromRsp((rdn & 7) << 2);
				else data = mSys.mRdp.ReadWord((rdn & 7) << 2, true);
				if (rtn != 0) mR[rtn] = data;
			}
		case 0x04: // MTC0
			{
				if ((rdn & 8) == 0) IoWriteFromRsp((rdn & 7) << 2, mR[rtn]);
				else
				{
					mDpcWrites++;
					mSys.mRdp.WriteWord((rdn & 7) << 2, mR[rtn], true);
				}
			}
		default: // INVALID, XDETECT & co (no-ops outside homebrew mode)
			if (((op >> 21) & 0x1f) < 0x10) Invalid();
		}
	}
}
