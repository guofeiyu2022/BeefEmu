// HLE boot hand-off (replaces what IPL1/IPL2 of the PIF ROM leave behind for IPL3). Everything that touches the
// Cpu class beyond the ICpu interface lives in this file so it is easy to adjust after integration.
//
// State after IPL2 (see N64_PORT.md / memory notes; osInfo word = PIF RAM 0x24, written by pif/hle.cpp Init):
//   PC = 0xFFFFFFFFA4000040 (IPL3 in DMEM), t3 = PC, sp = 0xFFFFFFFFA4001FF0,
//   s3 = osInfo bit 19 (romType: 0 cartridge, 1 64DD), s4 = tvType (1 NTSC, 0 PAL),
//   s5 = osInfo bit 17 (resetType: 0 cold boot), s6 = osInfo byte 1 (CIC seed), s7 = osInfo bit 18 | 6 (PAL),
//   cop0 Status = 0x34000000, Config = 0x0006E463.
using System;

namespace BeefEmu.N64;

static class N64Boot
{
	const uint64 DmemEntry = 0xFFFF'FFFF'A400'0040UL;

	static uint64 SignExt(uint32 v) => (uint64)(int64)(int32)v;

	// The only places (besides ApplyHleBootState) that use Cpu beyond the ICpu interface.
	// Cpu(Scheduler, IBus): registers its Thread with the scheduler when powered (Cpu.Power(false) must call
	// Thread.Create(N64System.Frequency) so that sched.mThreads[0] is the CPU thread).
	public static Cpu CreateCpu(Scheduler sched, IBus bus) => new Cpu(sched, bus);
	public static void PowerCpu(Cpu cpu) { cpu.Power(false); }

	public static void ApplyHleBootState(Cpu cpu, uint32 osInfoWord, bool pal)
	{
		uint32 w = osInfoWord;
		
		for (int i < 32) cpu.ipu.r[i] = 0;
		cpu.ipu.lo = 0;
		cpu.ipu.hi = 0;

		cpu.ipu.r[11] = DmemEntry;                        // t3
		cpu.ipu.r[19] = (w >> 19) & 1;                    // s3
		cpu.ipu.r[20] = pal ? 0 : 1;                      // s4
		cpu.ipu.r[21] = (w >> 17) & 1;                    // s5
		cpu.ipu.r[22] = (w >> 8) & 0xff;                  // s6
		cpu.ipu.r[23] = ((w >> 18) & 1) | (pal ? 6U : 0U); // s7
		cpu.ipu.r[29] = 0xFFFF'FFFF'A400'1FF0UL;          // sp
		cpu.ipu.r[31] = 0xFFFF'FFFF'A400'1550UL;          // ra (IPL2 leaves this in ra on real hardware)

		cpu.SetControlRegister(12, 0x3400'0000); // Status
		cpu.SetControlRegister(16, 0x0006'E463); // Config
		cpu.SetPc(DmemEntry);
	}
}
