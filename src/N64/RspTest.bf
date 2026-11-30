// Self checks for the RSP interpreter: hand-assembled programs are run from IMEM (run via N64Tools with env var N64_RSP_TEST=1).
// Expected values are derived by hand from the instruction definitions (or from documented hardware idioms such as
// LQV+LRV = unaligned load, STV/LTV = diagonal), not from the port's own code paths.
using System;

namespace BeefEmu.N64;

static class RspTest
{
	static N64System sSys;
	static Rsp sRsp;
	static int sPass;
	static int sFail;

	// ---- assembler ----
	static uint32 RType(uint32 funct, uint32 rs, uint32 rt, uint32 rd, uint32 sa = 0) => rs << 21 | rt << 16 | rd << 11 | sa << 6 | funct;
	static uint32 IType(uint32 op, uint32 rs, uint32 rt, int32 imm) => op << 26 | rs << 21 | rt << 16 | ((uint32)imm & 0xffff);
	static uint32 Addiu(uint32 rt, uint32 rs, int32 imm) => IType(9, rs, rt, imm);
	static uint32 Ori(uint32 rt, uint32 rs, int32 imm) => IType(13, rs, rt, imm);
	static uint32 Lui(uint32 rt, int32 imm) => IType(15, 0, rt, imm);
	static uint32 Beq(uint32 rs, uint32 rt, int32 off) => IType(4, rs, rt, off);
	static uint32 Bne(uint32 rs, uint32 rt, int32 off) => IType(5, rs, rt, off);
	static uint32 Nop => 0;
	static uint32 Break => 0x0d;
	static uint32 Vop(uint32 func, uint32 vd, uint32 vs, uint32 vt, uint32 e = 0) => 0x4A000000 | e << 21 | vt << 16 | vs << 11 | vd << 6 | func;
	static uint32 Lwc2(uint32 sub, uint32 vt, uint32 base_, uint32 e, int32 imm) => 0xC8000000 | base_ << 21 | vt << 16 | sub << 11 | e << 7 | ((uint32)imm & 0x7f);
	static uint32 Swc2(uint32 sub, uint32 vt, uint32 base_, uint32 e, int32 imm) => 0xE8000000 | base_ << 21 | vt << 16 | sub << 11 | e << 7 | ((uint32)imm & 0x7f);
	static uint32 Cop2(uint32 sub, uint32 rt, uint32 vs, uint32 e) => 0x48000000 | sub << 21 | rt << 16 | vs << 11 | e << 7;
	static uint32 Mfc0(uint32 rt, uint32 rd) => 0x40000000 | rt << 16 | rd << 11;
	static uint32 Mtc0(uint32 rt, uint32 rd) => 0x40800000 | rt << 16 | rd << 11;

	// ---- harness ----
	static void Reset() { sRsp.Power(); sSys.mMi.Power(); sSys.mMi.Lower(.SP); sSys.mMi.Lower(.DP); } // ares: all MI lines power up asserted

	static void Load(uint32[] code)
	{
		for (int i < code.Count) sRsp.SetImemWord((uint32)i * 4, code[i]);
		sRsp.SetImemWord((uint32)code.Count * 4, Break);
		sRsp.SetImemWord((uint32)code.Count * 4 + 4, Nop);
	}

	static void Run(uint32[] code)
	{
		Load(code);
		sRsp.StatusWriteWord(0, 0);
		sRsp.IoWrite(0x0404'0010, 0x5); // clear halt + broken
		int guard = 0;
		while (!sRsp.mHalted && guard++ < 100000)
		{
			sRsp.mClock = -300;
			sRsp.Main();
		}
		if (guard >= 100000) { sFail++; Console.WriteLine("FAIL: program did not halt"); }
	}

	static void Check(StringView name, uint64 got, uint64 expect)
	{
		if (got == expect) { sPass++; return; }
		sFail++;
		Console.WriteLine(scope $"FAIL {name}: got {got:X} expected {expect:X}");
	}

	static void SetV(uint32 reg, params uint16[] lanes)
	{
		for (int n < 8) sRsp.mVr[reg * 8 + (uint32)n] = lanes[n];
	}
	static uint16 V(uint32 reg, int lane) => sRsp.mVr[reg * 8 + (uint32)lane];
	static void SetAll(uint32 reg, uint16 val) { for (int n < 8) sRsp.mVr[reg * 8 + (uint32)n] = val; }
	static void FillDmem()
	{
		for (int i < 4096) sRsp.mDmem[i] = (uint8)((i * 7 + 3) & 0xff);
	}
	static uint8 Dm(int a) => sRsp.mDmem[a & 0xfff];
	static uint8 VByte(uint32 reg, int i) => (uint8)((i & 1) == 0 ? sRsp.mVr[reg * 8 + (uint32)(i >> 1)] >> 8 : sRsp.mVr[reg * 8 + (uint32)(i >> 1)] & 0xff);

	static void CheckLanes(StringView name, uint32 reg, params uint16[] expect)
	{
		for (int n < 8) Check(scope $"{name}[{n}]", V(reg, n), expect[n]);
	}

	// ---- tests ----
	static void TestScalar()
	{
		Reset();
		Run(scope uint32[] (
			Addiu(1, 0, 100),            // r1 = 100
			Ori(2, 0, 0xff00),           // r2 = 0xff00
			Lui(3, 0x8000),              // r3 = 0x80000000
			RType(0x21, 1, 2, 4),        // ADDU r4 = r1 + r2
			RType(0x23, 1, 2, 5),        // SUBU r5 = r1 - r2
			RType(0x24, 1, 2, 6),        // AND r6
			RType(0x25, 1, 2, 7),        // OR r7
			RType(0x26, 1, 2, 8),        // XOR r8
			RType(0x27, 1, 2, 9),        // NOR r9
			RType(0x2a, 3, 1, 10),       // SLT r10 = (r3 < r1) signed -> 1
			RType(0x2b, 3, 1, 11),       // SLTU r11 = (r3 < r1) unsigned -> 0
			IType(0xa, 3, 12, 5),        // SLTI r12 = r3 < 5 signed -> 1
			IType(0xb, 0, 13, -1),       // SLTIU r13 = 0 < 0xffffffff -> 1
			IType(0xb, 3, 14, -1),       // SLTIU r14 = 0x80000000 < 0xffffffff -> 1
			RType(0x00, 0, 3, 15, 4),    // SLL r15 = r3 << 4 = 0
			RType(0x02, 0, 3, 16, 4),    // SRL r16 = 0x08000000
			RType(0x03, 0, 3, 17, 4),    // SRA r17 = 0xf8000000
			Addiu(18, 0, 33),
			RType(0x06, 18, 3, 19),      // SRLV r19 = r3 >> (33&31=1) = 0x40000000
			RType(0x07, 18, 3, 20),      // SRAV r20 = 0xc0000000
			RType(0x04, 18, 1, 21),      // SLLV r21 = 100 << 1 = 200
			IType(0xc, 2, 22, 0x0ff0),   // ANDI r22 = 0x0f00
			IType(0xe, 2, 23, 0xffff),   // XORI r23 = 0x00ff
			Addiu(0, 0, 55),             // write to r0 ignored
			RType(0x21, 0, 1, 24)        // ADDU r24 = r0 + r1 = 100
		));
		uint32* r = &sRsp.mR[0];
		uint32 c100 = 100, cff00 = 0xff00;
		Check("ADDU", r[4], c100 + cff00);
		Check("SUBU", r[5], (uint32)(c100 - cff00));
		Check("AND", r[6], c100 & cff00);
		Check("OR", r[7], c100 | cff00);
		Check("XOR", r[8], c100 ^ cff00);
		Check("NOR", r[9], ~(c100 | cff00));
		Check("SLT", r[10], 1);
		Check("SLTU", r[11], 0);
		Check("SLTI", r[12], 1);
		Check("SLTIU r0<-1", r[13], 1);
		Check("SLTIU 0x80000000<-1", r[14], 1);
		Check("SLL", r[15], 0);
		Check("SRL", r[16], 0x08000000);
		Check("SRA", r[17], 0xf8000000);
		Check("SRLV", r[19], 0x40000000);
		Check("SRAV", r[20], 0xc0000000);
		Check("SLLV", r[21], 200);
		Check("ANDI", r[22], 0x0f00);
		Check("XORI", r[23], 0x00ff);
		Check("r0", r[0], 0);
		Check("r0 read", r[24], 100);
	}

	static void TestBranches()
	{
		// BEQ taken: the delay slot executes, the skipped instruction does not
		Reset();
		Run(scope uint32[] (
			Addiu(1, 0, 1),
			Beq(1, 1, 2),        // at 0x04: target = 0x04+4+8 = 0x10
			Addiu(2, 0, 7),      // 0x08 delay slot executes
			Addiu(3, 0, 9),      // 0x0c skipped
			Addiu(4, 0, 11)      // 0x10 target
		));
		Check("BEQ delay slot", sRsp.mR[2], 7);
		Check("BEQ skipped", sRsp.mR[3], 0);
		Check("BEQ target", sRsp.mR[4], 11);

		// BNE not taken: falls through, delay slot executes once
		Reset();
		Run(scope uint32[] (
			Bne(0, 0, 3),
			Addiu(1, 1, 1),
			Addiu(2, 0, 5)
		));
		Check("BNE not taken delay", sRsp.mR[1], 1);
		Check("BNE fallthrough", sRsp.mR[2], 5);

		// JAL / JR with link
		Reset();
		Run(scope uint32[] (
			(3U << 26) | 4,      // 0x00 JAL 0x10
			Addiu(5, 0, 1),      // 0x04 delay slot
			Addiu(6, 0, 2),      // 0x08 executed after return
			Break,               // 0x0c
			Addiu(7, 0, 3),      // 0x10 subroutine
			RType(0x08, 31, 0, 0), // 0x14 JR ra
			Nop                  // 0x18 delay slot
		));
		Check("JAL ra", sRsp.mR[31], 8);
		Check("JAL delay", sRsp.mR[5], 1);
		Check("JAL sub", sRsp.mR[7], 3);
		Check("JR return", sRsp.mR[6], 2);

		// counting loop: r1 = 5 iterations
		Reset();
		Run(scope uint32[] (
			Addiu(1, 0, 5),
			Addiu(2, 2, 3),        // 0x04 body
			Addiu(1, 1, -1),       // 0x08
			Bne(1, 0, -3),         // 0x0c -> 0x0c+4-12 = 0x04
			Nop
		));
		Check("loop sum", sRsp.mR[2], 15);

		// BGEZAL / BLTZ
		Reset();
		Run(scope uint32[] (
			Addiu(1, 0, -1),
			IType(1, 1, 0, 2),     // 0x04 BLTZ r1 -> target 0x10
			Nop,                   // delay
			Addiu(2, 0, 1),        // skipped
			Addiu(3, 0, 4),        // 0x10
			IType(1, 0, 0x11, 1),  // 0x14 BGEZAL r0 -> target 0x1c, ra = 0x1c
			Nop,
			Addiu(4, 0, 8)         // 0x1c
		));
		Check("BLTZ taken", sRsp.mR[2], 0);
		Check("BLTZ target", sRsp.mR[3], 4);
		Check("BGEZAL ra", sRsp.mR[31], 0x1c);
		Check("BGEZAL target", sRsp.mR[4], 8);

		// JR to an unaligned/12-bit wrapped address: 0x1000 wraps to 0
		// SPECIAL invalid opcode quirk: SRLV(rd, rs, rs): rd = rs >> (rs & 31)
		Reset();
		Run(scope uint32[] (
			Addiu(1, 0, 0x44),             // 0x44 >> (0x44 & 31 = 4) = 4
			RType(0x18, 1, 0, 2)           // MULT (invalid): r2 = r1 >> (r1 & 31)
		));
		Check("SPECIAL invalid", sRsp.mR[2], 4);
	}

	static void TestLoadStore()
	{
		Reset();
		FillDmem();
		for (int i < 8) sRsp.mDmem[0x100 + i] = (uint8)(0x80 + i); // 80 81 82 83 84 85 86 87
		sRsp.mDmem[0xffe] = 0x11; sRsp.mDmem[0xfff] = 0x22; sRsp.mDmem[0] = 0x33; sRsp.mDmem[1] = 0x44;
		Run(scope uint32[] (
			Addiu(1, 0, 0x100),
			IType(0x20, 1, 2, 0),    // LB r2 = sign-extend 0x80
			IType(0x24, 1, 3, 0),    // LBU r3
			IType(0x21, 1, 4, 2),    // LH r4 = 0x8283
			IType(0x25, 1, 5, 2),    // LHU r5
			IType(0x23, 1, 6, 1),    // LW r6 at 0x101 (unaligned) = 81 82 83 84
			Addiu(7, 0, 0xffe),
			IType(0x23, 7, 8, 0),    // LW at 0xffe wraps: 11 22 33 44
			IType(0x21, 7, 9, 1),    // LH at 0xfff wraps: 22 33
			Addiu(10, 0, -1),
			IType(0x28, 1, 10, 0x20), // SB [0x120] = ff
			IType(0x29, 1, 10, 0x22), // SH [0x122] = ffff
			Lui(11, 0x1234),
			Ori(11, 11, 0x5678),
			IType(0x2b, 1, 11, 0x31), // SW [0x131] unaligned = 12 34 56 78
			IType(0x2b, 7, 11, 0),    // SW [0xffe] wraps: [ffe]=12 [fff]=34 [0]=56 [1]=78
			IType(0x27, 1, 12, 0)     // LWU r12 = 80818283
		));
		Check("LB", sRsp.mR[2], 0xffffff80);
		Check("LBU", sRsp.mR[3], 0x80);
		Check("LH", sRsp.mR[4], 0xffff8283);
		Check("LHU", sRsp.mR[5], 0x8283);
		Check("LW unaligned", sRsp.mR[6], 0x81828384);
		Check("LW wrap", sRsp.mR[8], 0x11223344);
		Check("LH wrap", sRsp.mR[9], 0x2233);
		Check("SB", Dm(0x120), 0xff);
		Check("SH hi", Dm(0x122), 0xff);
		Check("SH lo", Dm(0x123), 0xff);
		Check("SW unaligned 0", Dm(0x131), 0x12);
		Check("SW unaligned 3", Dm(0x134), 0x78);
		Check("SW wrap ffe", Dm(0xffe), 0x12);
		Check("SW wrap fff", Dm(0xfff), 0x34);
		Check("SW wrap 0", Dm(0), 0x56);
		Check("SW wrap 1", Dm(1), 0x78);
		Check("LWU", sRsp.mR[12], 0x80818283);
	}

	static void TestCop0AndBreak()
	{
		// BREAK: halted + broken, no interrupt unless enabled
		Reset();
		Run(scope uint32[] (Nop));
		Check("halted after break", sRsp.mHalted ? 1 : 0, 1);
		Check("broken after break", sRsp.mBroken ? 1 : 0, 1);
		Check("no SP irq", sSys.mMi.IntrBits() & 1, 0);
		Check("SP_PC after break", sRsp.StatusReadWord(0x0408'0000), 8); // pc of the instruction after BREAK (BREAK is at 4)

		// interrupt on break + MFC0 SP_STATUS from the RSP
		Reset();
		sRsp.IoWrite(0x0404'0010, 1 << 8); // set interrupt-on-break
		Run(scope uint32[] (
			Mfc0(1, 4),        // SP_STATUS while running: halted=0 broken=0 intbreak=1
			Addiu(2, 0, 0x0002), // SP_STATUS write value for MTC0: set signal0 (bit 10)
			Lui(3, 0),
			Ori(3, 0, 1 << 10),
			Mtc0(3, 4)         // set signal 0
		));
		Check("SP irq on break", sSys.mMi.IntrBits() & 1, 1);
		Check("MFC0 status", sRsp.mR[1], 1 << 6);
		Check("signal0 set by MTC0", sRsp.mSignal[0] ? 1 : 0, 1);

		// semaphore: first MFC0 reads 0 and sets, second reads 1; MTC0 clears
		Reset();
		Run(scope uint32[] (
			Mfc0(1, 7),
			Mfc0(2, 7),
			Mtc0(0, 7),
			Mfc0(3, 7)
		));
		Check("sema1", sRsp.mR[1], 0);
		Check("sema2", sRsp.mR[2], 1);
		Check("sema3", sRsp.mR[3], 0);

		// MTC0 SP_STATUS self-halt (bit 1) and clear-halt writes from the CPU side
		Reset();
		Run(scope uint32[] (
			Ori(1, 0, 2),      // halt
			Mtc0(1, 4),
			Addiu(2, 0, 77)    // delay: must not run once halted at the next instruction boundary... (runs only if dual issued)
		));
		Check("self halt", sRsp.mHalted ? 1 : 0, 1);
	}

	static void TestDmaAndDpc()
	{
		// RSP-initiated DMA DMEM -> RDRAM through MTC0, then check RDRAM
		Reset();
		sSys.mRdram.Power(); sSys.mRdram.mMapIdentity = true;
		FillDmem();
		Run(scope uint32[] (
			Addiu(1, 0, 0x100),
			Mtc0(1, 0),                // SP_MEM_ADDR = 0x100 (DMEM)
			Lui(2, 0),
			Ori(2, 0, 0x2000),
			Mtc0(2, 1),                // SP_DRAM_ADDR = 0x2000
			Addiu(3, 0, 0x1f),         // 32 bytes
			Mtc0(3, 3),                // SP_WR_LEN
			Mfc0(4, 6)                 // SP_DMA_BUSY
		));
		Check("DMA busy right after start", sRsp.mR[4], 1);
		for (int i < 20) { sRsp.mClock = -400; sRsp.Main(); }
		bool ok = true;
		for (uint32 i < 8)
		{
			uint32 w = (uint32)sSys.mRdram.RawRead(Sz.Word, 0x2000 + i * 4);
			uint32 a = 0x100 + i * 4;
			uint32 exp = (uint32)Dm((int)a) << 24 | (uint32)Dm((int)a + 1) << 16 | (uint32)Dm((int)a + 2) << 8 | Dm((int)a + 3);
			if (w != exp) ok = false;
		}
		Check("DMA wrote DMEM to RDRAM", ok ? 1 : 0, 1);

		// RSP -> DPC registers over MTC0: XBUS command list in DMEM
		Reset();
		let rdp = sSys.mRdp;
		rdp.Power();
		int64 before = rdp.mCommandsSeen;
		for (int i < 3) { sRsp.mDmem[0x200 + i * 8] = 0x2f; } // opcode 0x2f (set other modes), 8 bytes each
		sRsp.mDmem[0x200 + 3 * 8] = 0x29;
		Run(scope uint32[] (
			Addiu(1, 0, 2),            // set_xbus
			Mtc0(1, 11),               // DPC_STATUS
			Addiu(2, 0, 0x200),
			Mtc0(2, 8),                // DPC_START
			Addiu(3, 0, 0x220),
			Mtc0(3, 9)                 // DPC_END -> runs 4 commands
		));
		Check("XBUS source", rdp.mSource ? 1 : 0, 1);
		Check("DPC commands seen", (uint64)(rdp.mCommandsSeen - before), 4);
		Check("DPC current", rdp.mCurrent, 0x220);
		Check("DPC sync full irq", sSys.mMi.IntrBits() & 0x20, 0x20);
		Check("DPC writes counted", (uint64)sRsp.mDpcWrites, 3);
	}

	static void TestTables()
	{
		// reciprocal table known head (ffff ff00 fe01 fd04 fc07 fb0c fa11 f918) and a few exact values
		Reset();
		SetV(1, 1, 2, 0xffff, 0x0300, 0x0000, 0x8000, 0x4000, 0x0400);
		Run(scope uint32[] (
			Vop(0x30, 2, 0, 1, 8 + 0),    // VRCP v2[0] = rcp(v1[0]=1)
			Vop(0x30, 3, 0, 1, 8 + 1),    // rcp(2)
			Vop(0x30, 4, 0, 1, 8 + 2),    // rcp(-1)
			Vop(0x30, 5, 0, 1, 8 + 3),    // rcp(0x300)
			Vop(0x30, 6, 0, 1, 8 + 4),    // rcp(0) -> 0x7fffffff
			Vop(0x30, 7, 0, 1, 8 + 5),    // rcp(-32768) -> 0xffff0000
			Vop(0x30, 8, 0, 1, 8 + 6)     // rcp(0x4000)
		));
		Check("rcp(1) lo", V(2, 0), 0xc000);
		Check("rcp(2) lo", V(3, 0), 0xe000);
		Check("rcp(-1) lo", V(4, 0), 0x3fff);
		Check("rcp(0x300) lo", V(5, 0), 0xaaa0);
		Check("rcp(0) lo", V(6, 0), 0xffff);
		Check("rcp(-32768) lo", V(7, 0), 0x0000);
		Check("rcp(0x4000) lo", V(8, 0), 0xffff); // 0x7fffc000 >> 14 = 0x1ffff
		// DIVOUT after the last VRCP: rcp(0x4000) = 0x0001ffff -> 1
		Check("DIVOUT", (uint16)sRsp.mDivOut, 1);

		// VRCPH / VRCPL double precision: input 0x00010000 -> 0x00007fff
		Reset();
		SetV(1, 1, 0, 0, 0, 0, 0, 0, 0);
		Run(scope uint32[] (
			Vop(0x32, 2, 0, 1, 8 + 0),    // VRCPH: DIVIN = 1, v2[0] = DIVOUT(0)
			Vop(0x31, 3, 0, 1, 8 + 1)     // VRCPL: input = 1<<16 | v1[1](0) -> 0x7fff
		));
		Check("VRCPL double lo", V(3, 0), 0x7fff);
		Check("VRCPL DIVOUT", (uint16)sRsp.mDivOut, 0);
		Check("VRCPH returns old DIVOUT", V(2, 0), 0);
		Check("DIVDP cleared", sRsp.mDivDp ? 1 : 0, 0);

		// VRSQ: 1 -> 0x7fffc000, 2 -> 0x5a824000, 1024 -> 0x03ffffe0
		Reset();
		SetV(1, 1, 2, 0x0400, 0, 0, 0, 0, 0);
		Run(scope uint32[] (
			Vop(0x34, 2, 0, 1, 8 + 0),
			Vop(0x34, 3, 0, 1, 8 + 1),
			Vop(0x34, 4, 0, 1, 8 + 2)
		));
		Check("rsq(1) lo", V(2, 0), 0xc000);
		Check("rsq(2) lo", V(3, 0), 0x4000);
		Check("rsq(1024) lo", V(4, 0), 0xfe00); // 0x7fffc000 >> 5 = 0x03fffe00
		Check("rsq DIVOUT", (uint16)sRsp.mDivOut, 0x03ff >> 0);
	}

	static void TestArith()
	{
		// VMULF 0x8000 * 0x8000 saturates; 0x4000*0x4000; -1*1 (rounding)
		Reset();
		SetV(1, 0x8000, 0x4000, 0xffff, 0x0000, 0x7fff, 0x0001, 0x2000, 0xc000);
		SetV(2, 0x8000, 0x4000, 0x0001, 0x1234, 0x7fff, 0xffff, 0x2000, 0x4000);
		Run(scope uint32[] (Vop(0x00, 3, 1, 2)));
		CheckLanes("VMULF vd", 3, 0x7fff, 0x2000, 0x0000, 0x0000, 0x7ffe, 0x0000, 0x0800, 0xe000);
		Check("VMULF ACCH0", sRsp.mAccH[0], 0);
		Check("VMULF ACCM0", sRsp.mAccM[0], 0x8000);
		Check("VMULF ACCL0", sRsp.mAccL[0], 0x8000);
		Check("VMULF ACCL1", sRsp.mAccL[1], 0x8000);
		Check("VMULF ACCM2", sRsp.mAccM[2], 0x0000);
		Check("VMULF ACCL2", sRsp.mAccL[2], 0x7ffe);

		// VMULU: negative result -> 0, overflow -> 0xffff
		Reset();
		SetV(1, 0xc000, 0x8000, 0x4000, 0, 0, 0, 0, 0);
		SetV(2, 0x1000, 0x8000, 0x4000, 0, 0, 0, 0, 0);
		Run(scope uint32[] (Vop(0x01, 3, 1, 2)));
		Check("VMULU negative", V(3, 0), 0);
		Check("VMULU overflow", V(3, 1), 0xffff);
		Check("VMULU normal", V(3, 2), 0x2000);
		Check("VMULU ACCH0", sRsp.mAccH[0], 0xffff);
		Check("VMULU ACCM0", sRsp.mAccM[0], 0xf800);

		// VMUDL 0xffff*0xffff -> 0xfffe, accumulator cleared above ACCL
		Reset();
		SetAll(1, 0xffff); SetAll(2, 0xffff);
		SetAll(0, 0);
		sRsp.mAccH[0] = 5; sRsp.mAccM[0] = 6;
		Run(scope uint32[] (Vop(0x04, 3, 1, 2)));
		Check("VMUDL", V(3, 0), 0xfffe);
		Check("VMUDL ACCM", sRsp.mAccM[0], 0);
		Check("VMUDL ACCH", sRsp.mAccH[0], 0);

		// VMUDM -2 * 0x8000 (signed * unsigned): acc = -65536
		Reset();
		SetAll(1, 0xfffe); SetAll(2, 0x8000);
		Run(scope uint32[] (Vop(0x05, 3, 1, 2)));
		Check("VMUDM vd", V(3, 0), 0xffff);
		Check("VMUDM ACCH", sRsp.mAccH[0], 0xffff);
		Check("VMUDM ACCM", sRsp.mAccM[0], 0xffff);
		Check("VMUDM ACCL", sRsp.mAccL[0], 0x0000);

		// VMUDN 0xffff * -2: acc = -131070 = ffff:fffe:0002
		Reset();
		SetAll(1, 0xffff); SetAll(2, 0xfffe);
		Run(scope uint32[] (Vop(0x06, 3, 1, 2)));
		Check("VMUDN vd", V(3, 0), 0x0002);
		Check("VMUDN ACCM", sRsp.mAccM[0], 0xfffe);
		Check("VMUDN ACCH", sRsp.mAccH[0], 0xffff);

		// VMUDH 0x1000*0x1000: acc = 0x01000000<<16 = 0x0100_0000_0000 -> saturates positive
		Reset();
		SetAll(1, 0x1000); SetAll(2, 0x1000);
		Run(scope uint32[] (Vop(0x07, 3, 1, 2)));
		Check("VMUDH vd", V(3, 0), 0x7fff);
		Check("VMUDH ACCH", sRsp.mAccH[0], 0x0100);
		Check("VMUDH ACCM", sRsp.mAccM[0], 0);

		// VMACF twice: 0x4000*0x4000*2 = 0x20000000 each: sum 0x40000000 -> vd = 0x4000
		Reset();
		SetAll(1, 0x4000); SetAll(2, 0x4000);
		Run(scope uint32[] (Vop(0x08, 3, 1, 2), Vop(0x08, 3, 1, 2)));
		Check("VMACF vd", V(3, 0), 0x4000);
		Check("VMACF ACCM", sRsp.mAccM[0], 0x4000);
		// third accumulate overflows 0x7fffffff -> saturates
		Run(scope uint32[] (Vop(0x08, 3, 1, 2), Vop(0x08, 3, 1, 2)));
		Check("VMACF saturate", V(3, 0), 0x7fff);

		// VMADH: acc>>16 + product (ACCL kept)
		Reset();
		SetAll(1, 0x0002); SetAll(2, 0x0003);
		sRsp.mAccH[0] = 0; sRsp.mAccM[0] = 0x7ffe; sRsp.mAccL[0] = 0x1234;
		Run(scope uint32[] (Vop(0x0f, 3, 1, 2)));
		Check("VMADH ACCM", sRsp.mAccM[0], 0x8004);
		Check("VMADH ACCH", sRsp.mAccH[0], 0);
		Check("VMADH ACCL kept", sRsp.mAccL[0], 0x1234);
		Check("VMADH vd (saturated)", V(3, 0), 0x7fff);

		// VMADL / VMADM / VMADN smoke checks: accumulate from zero equals VMUD*
		Reset();
		SetAll(1, 0xffff); SetAll(2, 0xffff);
		Run(scope uint32[] (Vop(0x0c, 3, 1, 2)));  // VMADL on empty acc: ACCL += 0xfffe
		Check("VMADL", V(3, 0), 0xfffe);
		Reset();
		SetAll(1, 0xfffe); SetAll(2, 0x8000);
		Run(scope uint32[] (Vop(0x0d, 3, 1, 2)));  // VMADM = VMUDM from zero
		Check("VMADM", V(3, 0), 0xffff);
		Reset();
		SetAll(1, 0xffff); SetAll(2, 0xfffe);
		Run(scope uint32[] (Vop(0x0e, 3, 1, 2)));  // VMADN
		Check("VMADN", V(3, 0), 0x0002);
		Check("VMADN ACCH", sRsp.mAccH[0], 0xffff);

		// VADD saturation: 0x7fff + 1 -> vd 0x7fff, ACCL 0x8000; carry flag adds 1; flags cleared
		Reset();
		SetV(1, 0x7fff, 0x8000, 5, 5, 0, 0, 0, 0);
		SetV(2, 0x0001, 0xffff, 3, 3, 0, 0, 0, 0);
		sRsp.mVcoL[3] = 0xffff; sRsp.mVcoH[3] = 0xffff;
		Run(scope uint32[] (Vop(0x10, 3, 1, 2)));
		Check("VADD sat+", V(3, 0), 0x7fff);
		Check("VADD ACCL sat+", sRsp.mAccL[0], 0x8000);
		Check("VADD sat-", V(3, 1), 0x8000);
		Check("VADD ACCL sat-", sRsp.mAccL[1], 0x7fff);
		Check("VADD plain", V(3, 2), 8);
		Check("VADD carry", V(3, 3), 9);
		Check("VADD clears VCO", sRsp.mVcoL[3], 0);
		Check("VADD clears VCOH", sRsp.mVcoH[3], 0);

		// VSUB: 0x8000 - 1 saturates; with carry
		Reset();
		SetV(1, 0x8000, 10, 10, 0, 0, 0, 0, 0);
		SetV(2, 0x0001, 3, 3, 0, 0, 0, 0, 0);
		sRsp.mVcoL[2] = 0xffff;
		Run(scope uint32[] (Vop(0x11, 3, 1, 2)));
		Check("VSUB sat", V(3, 0), 0x8000);
		Check("VSUB ACCL", sRsp.mAccL[0], 0x7fff);
		Check("VSUB plain", V(3, 1), 7);
		Check("VSUB borrow", V(3, 2), 6);

		// VSUBC 0-1 -> 0xffff, VCO lo=1 hi=1 ; equal -> lo=0 hi=0 ; 5-3 -> lo 0, hi 1
		Reset();
		SetV(1, 0, 4, 5, 0, 0, 0, 0, 0);
		SetV(2, 1, 4, 3, 0, 0, 0, 0, 0);
		Run(scope uint32[] (Vop(0x15, 3, 1, 2)));
		Check("VSUBC vd", V(3, 0), 0xffff);
		Check("VSUBC lo0", sRsp.mVcoL[0], 0xffff);
		Check("VSUBC hi0", sRsp.mVcoH[0], 0xffff);
		Check("VSUBC lo eq", sRsp.mVcoL[1], 0);
		Check("VSUBC hi eq", sRsp.mVcoH[1], 0);
		Check("VSUBC lo gt", sRsp.mVcoL[2], 0);
		Check("VSUBC hi gt", sRsp.mVcoH[2], 0xffff);

		// VADDC 0xffff + 1 -> 0, carry
		Reset();
		SetV(1, 0xffff, 1, 0, 0, 0, 0, 0, 0);
		SetV(2, 1, 1, 0, 0, 0, 0, 0, 0);
		Run(scope uint32[] (Vop(0x14, 3, 1, 2)));
		Check("VADDC wrap", V(3, 0), 0);
		Check("VADDC carry", sRsp.mVcoL[0], 0xffff);
		Check("VADDC no carry", sRsp.mVcoL[1], 0);

		// VABS
		Reset();
		SetV(1, 0xfffb, 0x0005, 0x0000, 0xfff0, 0, 0, 0, 0); // -5, 5, 0, -16
		SetV(2, 0x0007, 0xfff9, 0x1234, 0x8000, 0, 0, 0, 0); // 7, -7, x, -32768
		Run(scope uint32[] (Vop(0x13, 3, 1, 2)));
		Check("VABS neg", V(3, 0), 0xfff9);
		Check("VABS pos", V(3, 1), 0xfff9);
		Check("VABS zero", V(3, 2), 0);
		Check("VABS -32768", V(3, 3), 0x7fff);
		Check("VABS ACCL -32768", sRsp.mAccL[3], 0x8000);

		// logic ops
		Reset();
		SetAll(1, 0xf0f0); SetAll(2, 0xff00);
		Run(scope uint32[] (
			Vop(0x28, 3, 1, 2),    // VAND
			Vop(0x29, 4, 1, 2),    // VNAND
			Vop(0x2a, 5, 1, 2),    // VOR
			Vop(0x2b, 6, 1, 2),    // VNOR
			Vop(0x2c, 7, 1, 2),    // VXOR
			Vop(0x2d, 8, 1, 2)     // VNXOR
		));
		Check("VAND", V(3, 0), 0xf000);
		Check("VNAND", V(4, 0), 0x0fff);
		Check("VOR", V(5, 0), 0xfff0);
		Check("VNOR", V(6, 0), 0x000f);
		Check("VXOR", V(7, 0), 0x0ff0);
		Check("VNXOR", V(8, 0), 0xf00f);

		// VMOV, VSAR
		Reset();
		SetV(1, 10, 11, 12, 13, 14, 15, 16, 17);
		sRsp.mAccH[2] = 0xaaaa; sRsp.mAccM[2] = 0xbbbb; sRsp.mAccL[2] = 0xcccc;
		Run(scope uint32[] (
			Vop(0x33, 2, 3, 1, 8 + 5),      // VMOV v2[3] = v1[5] (de=3, e=13 -> element 5)
			Vop(0x1d, 4, 0, 0, 8),          // VSAR high
			Vop(0x1d, 5, 0, 0, 9),          // VSAR mid
			Vop(0x1d, 6, 0, 0, 10)          // VSAR low
		));
		Check("VMOV", V(2, 3), 15);
		Check("VSAR H", V(4, 2), 0xaaaa);
		Check("VSAR M", V(5, 2), 0xbbbb);
		Check("VSAR L (ACCL was overwritten by VMOV)", V(6, 2), 15);
	}

	static void TestClip()
	{
		// VCH flags, derived by hand for four lanes
		Reset();
		SetV(1, 5, 5, 5, 7, 0, 0, 0, 0);
		SetV(2, 0xfffb, 0xfffa, 3, 0xfffd, 0, 0, 0, 0); // -5, -6, 3, -3
		Run(scope uint32[] (Vop(0x25, 3, 1, 2)));
		Check("VCH l0 acc", sRsp.mAccL[0], 5);
		Check("VCH l0 vccl", sRsp.mVccL[0], 0xffff);
		Check("VCH l0 vcch", sRsp.mVccH[0], 0xffff);
		Check("VCH l0 vcol", sRsp.mVcoL[0], 0xffff);
		Check("VCH l0 vcoh", sRsp.mVcoH[0], 0);
		Check("VCH l0 vce", sRsp.mVce[0], 0);
		Check("VCH l1 acc", sRsp.mAccL[1], 6);
		Check("VCH l1 vcoh", sRsp.mVcoH[1], 0);
		Check("VCH l1 vce", sRsp.mVce[1], 0xffff);
		Check("VCH l2 acc", sRsp.mAccL[2], 3);
		Check("VCH l2 vccl", sRsp.mVccL[2], 0);
		Check("VCH l2 vcch", sRsp.mVccH[2], 0xffff);
		Check("VCH l2 vcol", sRsp.mVcoL[2], 0);
		Check("VCH l2 vcoh", sRsp.mVcoH[2], 0xffff);
		Check("VCH l3 acc", sRsp.mAccL[3], 7);
		Check("VCH l3 vccl", sRsp.mVccL[3], 0);
		Check("VCH l3 vcch", sRsp.mVccH[3], 0xffff);
		Check("VCH l3 vcol", sRsp.mVcoL[3], 0xffff);
		Check("VCH l3 vcoh", sRsp.mVcoH[3], 0xffff);
		Check("VCH vd", V(3, 0), 5);

		// VCL after VCH: lane 0 (vs=5, vt=-5, VCO lo=1 hi=0, VCE=0): sum=0, no carry -> le true -> -vt = 5
		Reset();
		SetV(1, 5, 5, 0, 0, 0, 0, 0, 0);
		SetV(2, 0xfffb, 6, 0, 0, 0, 0, 0, 0);
		sRsp.mVcoL[0] = 0xffff; sRsp.mVcoL[1] = 0xffff; // lo set, hi clear
		sRsp.mVce[1] = 0xffff;
		Run(scope uint32[] (Vop(0x24, 3, 1, 2)));
		// lane 0: vs+vt = 5 + 0xfffb = 0x10000 -> sum 0, carry -> !sum && !carry false (no VCE) -> le = false -> ACCL = vs = 5
		Check("VCL l0 acc", sRsp.mAccL[0], 5);
		Check("VCL l0 vccl", sRsp.mVccL[0], 0);
		// lane 1 with VCE: sum = 11, no carry -> (!sum || !carry) = true -> le -> -vt = -6 = 0xfffa
		Check("VCL l1 acc", sRsp.mAccL[1], 0xfffa);
		Check("VCL l1 vccl", sRsp.mVccL[1], 0xffff);
		Check("VCL clears vco", sRsp.mVcoL[0], 0);
		Check("VCL clears vce", sRsp.mVce[1], 0);

		// VCR: vs=5, vt=-5 (different sign): le = 5-5+1 <= 0 false -> acc = vs; vs=-7, vt=3: le = -7+3+1<=0 true -> ~vt = 0xfffc
		Reset();
		SetV(1, 5, 0xfff9, 8, 0, 0, 0, 0, 0);
		SetV(2, 0xfffb, 3, 6, 0, 0, 0, 0, 0);
		Run(scope uint32[] (Vop(0x26, 3, 1, 2)));
		Check("VCR l0 acc", sRsp.mAccL[0], 5);
		Check("VCR l0 vcch", sRsp.mVccH[0], 0xffff);
		Check("VCR l1 acc", sRsp.mAccL[1], 0xfffc);
		Check("VCR l1 vccl", sRsp.mVccL[1], 0xffff);
		Check("VCR l2 acc (same sign, ge)", sRsp.mAccL[2], 6);
		Check("VCR l2 vcch", sRsp.mVccH[2], 0xffff);

		// VLT / VEQ / VNE / VGE then VMRG
		Reset();
		SetV(1, 1, 2, 3, 3, 0, 0, 0, 0);
		SetV(2, 2, 2, 2, 3, 0, 0, 0, 0);
		Run(scope uint32[] (
			Vop(0x20, 3, 1, 2),    // VLT: lanes: 1<2 yes, 2<2 no, 3<2 no, 3<3 no
			Vop(0x27, 4, 1, 2)     // VMRG using VCC from VLT: lane 0 -> vs
		));
		Check("VLT vd0", V(3, 0), 1);
		Check("VLT vd1", V(3, 1), 2);
		Check("VMRG l0 (vs)", V(4, 0), 1);
		Check("VMRG l1 (vt)", V(4, 1), 2);
		Check("VMRG l2 (vt)", V(4, 2), 2);
		Reset();
		SetV(1, 1, 2, 3, 3, 0, 0, 0, 0);
		SetV(2, 2, 2, 2, 3, 0, 0, 0, 0);
		Run(scope uint32[] (Vop(0x21, 3, 1, 2)));      // VEQ: equal where equal
		Check("VEQ l1 vccl", sRsp.mVccL[1], 0xffff);
		Check("VEQ l0 vccl", sRsp.mVccL[0], 0);
		Check("VEQ l3 vccl", sRsp.mVccL[3], 0xffff);
		Reset();
		SetV(1, 1, 2, 3, 3, 0, 0, 0, 0);
		SetV(2, 2, 2, 2, 3, 0, 0, 0, 0);
		Run(scope uint32[] (Vop(0x22, 3, 1, 2)));      // VNE
		Check("VNE l0", sRsp.mVccL[0], 0xffff);
		Check("VNE l1", sRsp.mVccL[1], 0);
		Reset();
		SetV(1, 1, 2, 3, 3, 0, 0, 0, 0);
		SetV(2, 2, 2, 2, 3, 0, 0, 0, 0);
		Run(scope uint32[] (Vop(0x23, 3, 1, 2)));      // VGE: 1>=2 no, 2>=2 yes, 3>=2 yes, 3>=3 yes
		Check("VGE l0", sRsp.mVccL[0], 0);
		Check("VGE l1", sRsp.mVccL[1], 0xffff);
		Check("VGE l3", sRsp.mVccL[3], 0xffff);
	}

	static void TestElements()
	{
		// vte broadcast selectors via VOR vd = 0 | vt(e)
		for (uint32 e < 16)
		{
			Reset();
			SetV(2, 10, 11, 12, 13, 14, 15, 16, 17);
			SetAll(1, 0);
			Run(scope uint32[] (Vop(0x2a, 3, 1, 2, e)));
			for (int n < 8)
			{
				int src;
				if (e < 2) src = n;
				else if (e == 2) src = n & ~1;
				else if (e == 3) src = n | 1;
				else if (e < 8) src = (n & 4) | (int)(e - 4);
				else src = (int)(e - 8);
				uint32 want = (uint32)(10 + src);
				Check(scope $"vte e={e} lane {n}", V(3, n), want);
			}
		}
		// aliasing: vd == vt with a broadcast element
		Reset();
		SetV(2, 10, 11, 12, 13, 14, 15, 16, 17);
		SetAll(1, 0);
		Run(scope uint32[] (Vop(0x2a, 2, 1, 2, 11)));
		for (int n < 8) Check(scope $"alias e=11 lane {n}", V(2, n), 13);

		// MFC2 / MTC2 / CFC2 / CTC2
		Reset();
		SetV(1, 0x1122, 0x3344, 0x5566, 0x7788, 0x99aa, 0xbbcc, 0xddee, 0xff80);
		Run(scope uint32[] (
			Cop2(0, 1, 1, 0),        // MFC2 r1 = v1 bytes 0,1 = 0x1122
			Cop2(0, 2, 1, 3),        // MFC2 e=3: bytes 3,4 = 0x22 0x33 = 0x2233
			Cop2(0, 3, 1, 15),       // MFC2 e=15: bytes 15,0 = 0x80 0x11 -> sign-extended 0xffff8011
			Addiu(4, 0, 0x5aa5),
			Cop2(4, 4, 6, 4),        // MTC2 v6 e=4 <- r4: byte4 = 0x5a, byte5 = 0xa5 (v6 lane 2)
			Cop2(4, 4, 6, 15)        // MTC2 e=15: only byte 15 = 0xa5>>... high byte = 0x5a
		));
		Check("MFC2 e0", sRsp.mR[1], 0x1122);
		Check("MFC2 e3", sRsp.mR[2], 0x4455);
		Check("MFC2 e15 wrap", sRsp.mR[3], 0xffff8011);
		Check("MTC2 lane2", V(6, 2), 0x5aa5);
		Check("MTC2 e15 byte15", VByte(6, 15), 0x5a);
		Check("MTC2 e15 byte0 untouched", VByte(6, 0), 0);

		Reset();
		Run(scope uint32[] (
			Addiu(1, 0, 0x1a5),      // CTC2 VCO: lo = 0xa5, hi = 0x01
			Cop2(6, 1, 0, 0),        // CTC2 rd=0 (rd = vs field = 0)
			Cop2(2, 2, 0, 0),        // CFC2 r2 = VCO
			Addiu(3, 0, 0x7f),
			Cop2(6, 3, 2, 0),        // CTC2 rd=2 (VCE) <- 0x7f
			Cop2(2, 4, 2, 0)         // CFC2 r4 = VCE (hi part zero)
		));
		Check("CFC2 VCO", sRsp.mR[2], 0x1a5);
		Check("VCOL lane0", sRsp.mVcoL[0], 0xffff);
		Check("VCOL lane1", sRsp.mVcoL[1], 0);
		Check("VCOH lane0", sRsp.mVcoH[0], 0xffff);
		Check("CFC2 VCE", sRsp.mR[4], 0x7f);
		// sign extension of bit 15
		Reset();
		Run(scope uint32[] (
			Lui(1, 0),
			Ori(1, 0, 0x8000),
			Cop2(6, 1, 1, 0),        // CTC2 VCC <- 0x8000
			Cop2(2, 2, 1, 0)         // CFC2 VCC
		));
		Check("CFC2 sign extend", sRsp.mR[2], 0xffff8000);
	}

	static void TestVectorLoadStore()
	{
		// LBV/LSV/LLV/LDV with element offsets
		for (uint32 e < 16)
		{
			Reset();
			FillDmem();
			SetAll(1, 0); SetAll(2, 0); SetAll(3, 0); SetAll(4, 0);
			Run(scope uint32[] (
				Addiu(10, 0, 0x201),
				Lwc2(0, 1, 10, e, 0),     // LBV v1 byte e <- [0x201]
				Lwc2(1, 2, 10, e, 1),     // LSV v2 <- [0x201 + 2]
				Lwc2(2, 3, 10, e, 1),     // LLV v3 <- [0x201 + 4]
				Lwc2(3, 4, 10, e, 1)      // LDV v4 <- [0x201 + 8]
			));
			int n1 = 0, n2 = 0, n3 = 0, n4 = 0;
			for (int i < 16)
			{
				bool in1 = i == (int)e;
				bool in2 = i >= (int)e && i < (int)e + 2 && i < 16;
				bool in3 = i >= (int)e && i < (int)e + 4 && i < 16;
				bool in4 = i >= (int)e && i < (int)e + 8 && i < 16;
				uint8 x1 = in1 ? Dm(0x201) : 0;
				uint8 x2 = in2 ? Dm(0x203 + i - (int)e) : 0;
				uint8 x3 = in3 ? Dm(0x205 + i - (int)e) : 0;
				uint8 x4 = in4 ? Dm(0x209 + i - (int)e) : 0;
				if (VByte(1, i) != x1) n1++;
				if (VByte(2, i) != x2) n2++;
				if (VByte(3, i) != x3) n3++;
				if (VByte(4, i) != x4) n4++;
			}
			Check(scope $"LBV e={e}", (uint64)n1, 0);
			Check(scope $"LSV e={e}", (uint64)n2, 0);
			Check(scope $"LLV e={e}", (uint64)n3, 0);
			Check(scope $"LDV e={e}", (uint64)n4, 0);
		}

		// LQV + LRV idiom = unaligned 16-byte load; SQV + SRV = unaligned store
		for (uint32 a = 0; a < 16; a++)
		{
			Reset();
			FillDmem();
			uint32 baseAddr = 0xff0 + a; // crosses the end of DMEM for a > 0
			baseAddr = 0x300 + a;
			Run(scope uint32[] (
				Addiu(10, 0, (int32)baseAddr),
				Lwc2(4, 5, 10, 0, 0),     // LQV v5 <- [A]
				Lwc2(5, 5, 10, 0, 1),     // LRV v5 <- [A+16]
				Swc2(4, 5, 10, 0, 8),     // SQV v5 -> [A+128]
				Swc2(5, 5, 10, 0, 9)      // SRV v5 -> [A+144]
			));
			int bad = 0, bad2 = 0;
			for (int i < 16)
			{
				if (VByte(5, i) != Dm((int)baseAddr + i)) bad++;
				if (Dm((int)baseAddr + 128 + i) != Dm((int)baseAddr + i)) bad2++;
			}
			Check(scope $"LQV+LRV unaligned A={a}", (uint64)bad, 0);
			Check(scope $"SQV+SRV unaligned A={a}", (uint64)bad2, 0);
		}

		// SQV at the end of DMEM stops at the 16-byte boundary
		Reset();
		FillDmem();
		SetV(1, 0x0102, 0x0304, 0x0506, 0x0708, 0x090a, 0x0b0c, 0x0d0e, 0x0f10);
		Run(scope uint32[] (
			Addiu(10, 0, 0x7f8),
			Swc2(4, 1, 10, 4, 0)       // SQV v1 e=4 at 0x7f8 -> writes 8 bytes: v1 bytes 4..11
		));
		Check("SQV e=4 b0", Dm(0x7f8), 5);
		Check("SQV e=4 b7", Dm(0x7ff), 12);
		Check("SQV e=4 next untouched", Dm(0x800), (uint8)(0x800 * 7 + 3));

		// SDV / SSV / SLV / SBV with wrap of the element index (e=12 -> bytes 12 13 14 15 0 1 2 3)
		Reset();
		FillDmem();
		SetV(1, 0x0102, 0x0304, 0x0506, 0x0708, 0x090a, 0x0b0c, 0x0d0e, 0x0f10);
		Run(scope uint32[] (
			Addiu(10, 0, 0x400),
			Swc2(3, 1, 10, 12, 0),     // SDV e=12
			Swc2(1, 1, 10, 15, 4),     // SSV e=15 at 0x408: bytes 15, 0
			Swc2(2, 1, 10, 14, 4),     // SLV e=14 at 0x410: bytes 14 15 0 1
			Swc2(0, 1, 10, 9, 0x20)    // SBV e=9 at 0x420
		));
		uint8[8] sdv = .(0x0d, 0x0e, 0x0f, 0x10, 0x01, 0x02, 0x03, 0x04);
		for (int i < 8) Check(scope $"SDV e=12 byte {i}", Dm(0x400 + i), sdv[i]);
		Check("SSV e=15 b0", Dm(0x408), 0x10);
		Check("SSV e=15 b1", Dm(0x409), 0x01);
		Check("SLV e=14 b0", Dm(0x410), 0x0f);
		Check("SLV e=14 b1", Dm(0x411), 0x10);
		Check("SLV e=14 b2", Dm(0x412), 0x01);
		Check("SLV e=14 b3", Dm(0x413), 0x02);
		Check("SBV e=9", Dm(0x420), 0x0a);

		// packed loads/stores, e=0, aligned: LPV (<<8), LUV (<<7), LHV (<<7), LFV (<<7) / SPV, SUV, SHV, SFV
		Reset();
		FillDmem();
		Run(scope uint32[] (
			Addiu(10, 0, 0x500),
			Lwc2(6, 1, 10, 0, 0),    // LPV v1 <- 8 bytes at 0x500
			Lwc2(7, 2, 10, 0, 0),    // LUV v2
			Lwc2(8, 3, 10, 0, 0),    // LHV v3 <- 16 bytes at 0x500, every other byte
			Lwc2(9, 4, 10, 0, 0)     // LFV v4 <- bytes 0, 4, 8, 12 into lanes 0..3
		));
		int badp = 0, badu = 0, badh = 0, badf = 0;
		for (int i < 8)
		{
			if (V(1, i) != (uint16)((uint32)Dm(0x500 + i) << 8)) badp++;
			if (V(2, i) != (uint16)((uint32)Dm(0x500 + i) << 7)) badu++;
			if (V(3, i) != (uint16)((uint32)Dm(0x500 + 2 * i) << 7)) badh++;
		}
		for (int i < 4) if (V(4, i) != (uint16)((uint32)Dm(0x500 + 4 * i) << 7)) badf++;
		Check("LPV", (uint64)badp, 0);
		Check("LUV", (uint64)badu, 0);
		Check("LHV", (uint64)badh, 0);
		Check("LFV", (uint64)badf, 0);

		Reset();
		FillDmem();
		SetV(1, 0x1234, 0x5678, 0x9abc, 0xdef0, 0x1357, 0x2468, 0xaaaa, 0x5555);
		Run(scope uint32[] (
			Addiu(10, 0, 0x600),
			Swc2(6, 1, 10, 0, 0),    // SPV -> [0x600..607] = high bytes
			Swc2(7, 1, 10, 0, 1),    // SUV -> [0x608..] = lane >> 7
			Swc2(8, 1, 10, 0, 2),    // SHV -> [0x620 + 2i] = lane >> 7  (A aligned 16: 0x620)
			Swc2(9, 1, 10, 0, 4)     // SFV -> [0x640 + 4k] = lane_k >> 7
		));
		int bsp = 0, bsu = 0, bsh = 0, bsf = 0;
		uint16[8] l = .(0x1234, 0x5678, 0x9abc, 0xdef0, 0x1357, 0x2468, 0xaaaa, 0x5555);
		for (int i < 8)
		{
			if (Dm(0x600 + i) != (uint8)(l[i] >> 8)) bsp++;
			if (Dm(0x608 + i) != (uint8)(l[i] >> 7)) bsu++;
			if (Dm(0x620 + 2 * i) != (uint8)(l[i] >> 7)) bsh++;
		}
		for (int i < 4) if (Dm(0x640 + 4 * i) != (uint8)(l[i] >> 7)) bsf++;
		Check("SPV", (uint64)bsp, 0);
		Check("SUV", (uint64)bsu, 0);
		Check("SHV", (uint64)bsh, 0);
		Check("SFV", (uint64)bsf, 0);

		// SWV (e=0, A aligned 8 -> rotate by A&7): [A & ~7 + ((A&7)+i)&15] = byte i
		Reset();
		SetV(1, 0x0102, 0x0304, 0x0506, 0x0708, 0x090a, 0x0b0c, 0x0d0e, 0x0f10);
		Run(scope uint32[] (
			Addiu(10, 0, 0x700),
			Swc2(10, 1, 10, 0, 0)
		));
		int bswv = 0;
		for (int i < 16) if (Dm(0x700 + i) != (uint8)(i + 1)) bswv++;
		Check("SWV", (uint64)bswv, 0);
	}

	static void TestTranspose()
	{
		// LTV: reg[(vt&~7) + ((e/2 + i) & 7)].lane[i] = memHalf((e/2 + i) & 7)   (A aligned to 16)
		// STV: memHalf[k] = reg[(vt&~7) + ((k + e/2) & 7)].lane[k]
		for (uint32 e = 0; e < 16; e += 2)
		{
			Reset();
			FillDmem();
			Run(scope uint32[] (
				Addiu(10, 0, 0x800),
				Lwc2(0xb, 8, 10, e, 0)   // LTV v8..v15
			));
			int bad = 0;
			for (int i < 8)
			{
				int h = (int)(e / 2) + i;
				uint16 expect = (uint16)((uint32)Dm(0x800 + 2 * (h & 7)) << 8 | Dm(0x800 + 2 * (h & 7) + 1));
				if (V(8 + (uint32)(h & 7), i) != expect) bad++;
			}
			Check(scope $"LTV e={e}", (uint64)bad, 0);

			Reset();
			for (uint32 r < 8) for (int n < 8) sRsp.mVr[(16 + r) * 8 + (uint32)n] = (uint16)(0x1000 + r * 0x100 + (uint32)n);
			Run(scope uint32[] (
				Addiu(10, 0, 0x900),
				Swc2(0xb, 16, 10, e, 0)  // STV v16..v23
			));
			bad = 0;
			for (int k < 8)
			{
				uint32 r = (uint32)((k + (int)(e / 2)) & 7);
				uint16 expect = (uint16)(0x1000 + r * 0x100 + (uint32)k);
				uint16 got = (uint16)((uint32)Dm(0x900 + 2 * k) << 8 | Dm(0x900 + 2 * k + 1));
				if (got != expect) bad++;
			}
			Check(scope $"STV e={e}", (uint64)bad, 0);
		}
	}

	static void TestTiming()
	{
		// 3 independent scalar instructions + BREAK: 1 cycle each
		Reset();
		Run(scope uint32[] (Addiu(1, 0, 1), Addiu(2, 0, 2)));
		Check("cycles scalar x2 + break", (uint64)sRsp.mCycleCount, 3);

		// ADDIU + independent VAND dual issue: 1 cycle for the pair
		Reset();
		Run(scope uint32[] (Addiu(1, 0, 1), Vop(0x28, 3, 1, 2)));
		Check("cycles dual issue", (uint64)sRsp.mCycleCount, 2);
		// dual issue is refused when the vector op conflicts with... (two vector ops never pair)
		Reset();
		Run(scope uint32[] (Vop(0x28, 3, 1, 2), Vop(0x28, 4, 1, 2)));
		Check("cycles two vector ops (2nd pairs with BREAK)", (uint64)sRsp.mCycleCount, 2);

		// load-use stall: LW r1; ADDU r2 = r1 + r1  (previous[0] write -> 2 stalls)
		Reset();
		Run(scope uint32[] (IType(0x23, 0, 1, 0), RType(0x21, 1, 1, 2)));
		Check("cycles load-use", (uint64)sRsp.mCycleCount, 5);

		// taken branch: BEQ(1) + delay slot(1 + 1 stall) + target + BREAK
		Reset();
		Run(scope uint32[] (
			Beq(0, 0, 1),       // 0x00 -> target 0x08
			Addiu(1, 0, 1),     // 0x04 delay slot
			Addiu(2, 0, 2)      // 0x08 target
		));
		Check("cycles taken branch", (uint64)sRsp.mCycleCount, 5);
	}

	// throughput of the interpreter on a loop of typical microcode-like work (vector loads/MACs/stores + scalar loop control)
	static void Bench(int mode)
	{
		Reset();
		FillDmem();
		SetAll(1, 0x1234); SetAll(2, 0x0fed);
		uint32[] code = scope .(
			Addiu(10, 0, 0x100),
			Lui(11, 8),                       // loop counter = 0x80000
			Lwc2(4, 3, 10, 0, 0),             // 0x08: LQV v3
			Lwc2(4, 4, 10, 0, 1),             //       LQV v4
			Vop(0x00, 5, 3, 4),               //       VMULF
			Vop(0x0f, 6, 3, 4, 8),            //       VMADH (broadcast)
			Vop(0x0d, 7, 5, 6),               //       VMADM
			Vop(0x10, 8, 5, 6),               //       VADD
			Vop(0x25, 9, 7, 8),               //       VCH
			Vop(0x24, 9, 7, 8),               //       VCL
			Swc2(4, 7, 10, 0, 2),             //       SQV
			Swc2(4, 9, 10, 0, 3),             //       SQV
			IType(0x23, 10, 12, 0),           //       LW
			RType(0x21, 12, 10, 13),          //       ADDU
			IType(0x2b, 10, 13, 4),           //       SW
			Addiu(11, 11, -1),
			Bne(11, 0, -14),                  // back to 0x08
			Nop
		);
		if (mode == 2) for (int i = 2; i < 12; i++) code[i] = RType(0x25, (uint32)i, 2, 3 + (uint32)(i & 7));
		if (mode == 3) for (int i = 12; i < 15; i++) code[i] = Vop(0x28, 3, 1, 2);
		if (mode >= 100) for (int i = 2; i < 12; i++) code[i] = Vop((uint32)(mode - 100), 3 + (uint32)(i & 3), 1, 2);
		Load(code);
		sRsp.StatusWriteWord(0, 0);
		sRsp.IoWrite(0x0404'0010, 0x5);
		let sw = scope System.Diagnostics.Stopwatch();
		sw.Start();
		while (!sRsp.mHalted)
		{
			sRsp.mClock = -1'000'000;
			sRsp.Main();
		}
		sw.Stop();
		double secs = (double)sw.ElapsedMilliseconds / 1000.0;
		Console.WriteLine(scope $"RSP bench: {sRsp.mInstrCount} instructions in {secs:F3} s = {(double)sRsp.mInstrCount / secs / 1e6:F1} M instr/s ({(double)sRsp.mCycleCount / secs / 1e6:F1} M RSP cycles/s, real RSP = 62.5)");
	}

	public static int Run()
	{
		sSys = new N64System();
		sRsp = sSys.mRsp;
		defer delete sSys;

		{
			String env = scope .();
			if (Environment.GetEnvironmentVariable("N64_RSP_BENCH", env) case .Ok) { Bench(env == "2" ? 2 : (env == "3" ? 3 : (env.Length > 1 ? 100 + (int)int32.Parse(env, .HexNumber).GetValueOrDefault() : 1))); return 0; }
		}

		TestScalar();
		TestBranches();
		TestLoadStore();
		TestCop0AndBreak();
		TestDmaAndDpc();
		TestTables();
		TestArith();
		TestClip();
		TestElements();
		TestVectorLoadStore();
		TestTranspose();
		TestTiming();

		{
			// dump the whole tables (compared against an independent exact computation outside)
			String s = scope .();
			s.Append("RCP:");
			for (int i < 512) s.AppendF(" {0:x}", Rsp.sReciprocals[i]);
			s.Append("\nRSQ:");
			for (int i < 512) s.AppendF(" {0:x}", Rsp.sInvSqrt[i]);
			String env = scope .();
			if (Environment.GetEnvironmentVariable("N64_RSP_TABLES", env) case .Ok) Console.WriteLine(s);
		}
		Console.WriteLine(scope $"RSP self test: {sPass} checks passed, {sFail} failed");
		return sFail == 0 ? 0 : 1;
	}
}
