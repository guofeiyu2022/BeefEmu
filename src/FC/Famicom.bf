// Ported from ares (ISC license), ares/fc/{fc,system/system,cpu/*}
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// ares runs CPU, APU, cartridge and PPU as libco coroutines kept in step by a clock-based Thread
// scheduler. Beef has no coroutines, so the CPU is the master and the other components are plain
// "Tick()" state machines that the CPU drives from Step(), using the exact same rule ares uses:
//
//   CPU:   while (slave.clock < cpu.clock) resume slave
//   slave: after each tick, yield back to the CPU only once slave.clock > cpu.clock
//
// Thread clocks start at their scheduler uniqueID (apu 0, cartridge 1, cpu 2, ppu 3), which is what
// breaks ties between components in ares; the same offsets are used here.
using System;

namespace BeefEmu.FC;

enum Region
{
	NTSCJ,
	NTSCU,
	PAL,
	Dendy
}

class Famicom
{
	public Region mRegion = .NTSCU;
	public uint32 mCpuDivider = 12;

	public Cpu mCpu;
	public Apu mApu;
	public Ppu mPpu;
	public Board mCart;
	public Gamepad mPad1 = new .() ~ delete _;
	public Gamepad mPad2 = new .() ~ delete _;

	// Master clocks (see header comment)
	public uint64 mClkApu;
	public uint64 mClkCart;
	public uint64 mClkCpu;
	public uint64 mClkPpu;

	// Raised by the PPU at the end of a frame; the host loop returns after the current instruction.
	public bool mFrameReady;

	public bool IsPal => mRegion == .PAL;

	public this(Region region)
	{
		mRegion = region;
		switch (region)
		{
		case .NTSCJ, .NTSCU: mCpuDivider = 12;
		case .PAL: mCpuDivider = 16;
		case .Dendy: mCpuDivider = 15;
		}
		mCpu = new Cpu(this);
		mApu = new Apu(this);
		mPpu = new Ppu(this);
	}

	public ~this()
	{
		delete mCpu;
		delete mApu;
		delete mPpu;
		delete mCart;
	}

	public void InsertCartridge(Board board)
	{
		delete mCart;
		mCart = board;
		board.mSys = this;
	}

	// System::power(): APU first, then cartridge, CPU, PPU. The order decides scheduler IDs.
	public void Power(bool reset)
	{
		mApu.Power(reset);
		mCart.Power();
		mCpu.Power(reset);
		mPpu.Power(reset);

		// scheduler.power(cpu): every thread clock = its uniqueID
		mClkApu = 0;
		mClkCart = 1;
		mClkCpu = 2;
		mClkPpu = 3;
		mFrameReady = false;
	}

	// Called by Cpu.Step() after the CPU has consumed one bus cycle.
	public void Synchronize()
	{
		if (mClkApu < mClkCpu)
		{
			repeat { mApu.Tick(); } while (mClkApu <= mClkCpu);
		}
		if (mClkCart < mClkCpu)
		{
			repeat { mCart.Tick(); } while (mClkCart <= mClkCpu);
		}
		if (mClkPpu < mClkCpu)
		{
			repeat { mPpu.Tick(); } while (mClkPpu <= mClkCpu);
		}
	}

	// Runs until the PPU finishes a frame (System::run -> scheduler.enter() until Event::Frame).
	public void RunFrame()
	{
		mFrameReady = false;
		while (!mFrameReady)
			mCpu.Main();
	}
}
