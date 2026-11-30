// Ported from ares (ISC license), ares/gba/{gba.hpp,system/*,display/*,player/*}
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;
using System.IO;
using System.Collections;

namespace BeefEmu.GBA;

// BIOS: 16 KiB, read-protected (ares system/bios.cpp)
class Bios
{
	Gba mGba;
	public uint8[] mRom = new uint8[16 * 1024] ~ delete _;
	public bool mLoaded;
	public uint32 mMdr;

	public this(Gba gba) { mGba = gba; }

	public bool Load(Span<uint8> data)
	{
		if (data.Length != 16 * 1024) return false;
		for (int i < data.Length) mRom[i] = data[i];
		mLoaded = true;
		return true;
	}

	public uint32 ReadROM(uint32 address)
	{
		var address;
		address &= 0x1ffffff & ~3U;
		address &= 0x3fff;
		mMdr = mRom[address] | ((uint32)mRom[address + 1] << 8) | ((uint32)mRom[address + 2] << 16) | ((uint32)mRom[address + 3] << 24);
		return mMdr;
	}

	public uint32 Read(uint32 mode, uint32 address)
	{
		var address;
		address &= 0x1ffffff; // n25
		// unmapped memory
		if (address >= 0x0000'4000) return mGba.mCpu.mMdr; // 0000'4000-01ff'ffff

		// GBA BIOS is read-protected; only the BIOS itself can read its own memory
		// when accessed elsewhere; this should return the last value read by the BIOS program
		if (!mGba.mCpu.mMemBiosSwap)
		{
			if (mGba.mCpu.R(15) < 0x0000'4000) mMdr = ReadROM(address);
		}
		else
		{
			if (mGba.mCpu.R(15) > 0x01ff'ffff && mGba.mCpu.R(15) < 0x0200'4000) mMdr = ReadROM(address);
		}
		return mMdr;
	}

	public void Write(uint32 mode, uint32 address, uint32 word) {}
}

// Keypad state shared with the frontend (ares System::Controls)
class Keys
{
	public bool up, down, left, right, b, a, l, r, select, start;
	public bool yHold, upLatch, downLatch;
	public bool xHold, leftLatch, rightLatch;

	public void Poll()
	{
		if (!(up & down))
		{
			yHold = false; upLatch = up; downLatch = down;
		}
		else if (!yHold)
		{
			yHold = true;
			let t = upLatch; upLatch = downLatch; downLatch = t;
		}

		if (!(left & right))
		{
			xHold = false; leftLatch = left; rightLatch = right;
		}
		else if (!xHold)
		{
			xHold = true;
			let t = leftLatch; leftLatch = rightLatch; rightLatch = t;
		}
	}
}

// Player (Game Boy Player support is not ported). ares always creates this 1 kHz thread, even for a plain
// GBA, so it is kept: it takes thread ID 0 and shifts every other ID, which decides ties between threads.
class Player : IThreadMain
{
	Gba mGba;
	public Thread mThread;

	public this(Gba gba)
	{
		mGba = gba;
		mThread = new Thread(gba.mSched, this);
	}

	public ~this() { delete mThread; }

	public void Main()
	{
		Step(1);
	}

	void Step(uint32 clocks)
	{
		mThread.Step(clocks);
		mThread.Synchronize(mGba.mCpu.mThread);
	}

	public void Power()
	{
		mThread.Create(1000);
	}
}

// Display: vcounter / hcounter timing, vblank and hblank IRQs and DMA triggers. Exists in ares so the CPU and PPU
// can run out-of-order.
//   hdraw: 1006 cycles, hblank: 226 cycles, scanline: 1232 cycles
//   vdraw: 160 scanlines, vblank: 68 scanlines, frame: 228 scanlines
class Display : IThreadMain, IIo
{
	Gba mGba;
	public Thread mThread;

	public bool mVblank;
	public bool mHblank;
	public bool mVcoincidence;
	public bool mIrqVblank;
	public bool mIrqHblank;
	public bool mIrqVcoincidence;
	public uint32 mVcompare;   // n8
	public uint32 mVcounter;   // n16
	bool mVideoCapture;

	public this(Gba gba)
	{
		mGba = gba;
		mThread = new Thread(gba.mSched, this);
	}

	public ~this() { delete mThread; }

	void Step(uint32 clocks)
	{
		mThread.Step(clocks);
		mThread.Synchronize(mGba.mCpu.mThread);
	}

	public void Main()
	{
		let cpu = mGba.mCpu;
		cpu.KeypadRun();
		mVblank = mVcounter >= 160 && mVcounter <= 226;
		Step(1);

		mVcoincidence = mVcounter == mVcompare;
		if (mVcounter == 160)
		{
			if (mIrqVblank) cpu.SetInterruptFlag(GbaCpu.InterruptBits.VBlank);
		}
		Step(1);

		if (mIrqVcoincidence)
		{
			if (mVcoincidence) cpu.SetInterruptFlag(GbaCpu.InterruptBits.VCoincidence);
		}
		if (mVcounter == 160)
		{
			cpu.DmaVblank();
		}
		Step(3);

		if (mVcounter == 162)
		{
			if (mVideoCapture) cpu.mDmaChannel[3].enable = false;
			mVideoCapture = !mVideoCapture && cpu.mDmaChannel[3].timingMode == 3 && cpu.mDmaChannel[3].enable;
		}
		if (mVcounter >= 2 && mVcounter < 162 && mVideoCapture) cpu.DmaHDMA();
		Step(1002);

		mHblank = true;
		Step(1);

		if (mIrqHblank) cpu.SetInterruptFlag(GbaCpu.InterruptBits.HBlank);
		Step(1);

		if (mVcounter < 160) cpu.DmaHblank();
		Step(223);

		mHblank = false;
		mVcounter++;
		if (mVcounter == 228) mVcounter = 0;
	}

	public void Power(Bus bus)
	{
		mThread.Create(Gba.Frequency);
		for (uint32 n = 0x004; n <= 0x007; n++) bus.mIo[n] = this;
		mVblank = false; mHblank = false; mVcoincidence = false;
		mIrqVblank = false; mIrqHblank = false; mIrqVcoincidence = false;
		mVcompare = 0; mVcounter = 0; mVideoCapture = false;
	}

	// ---- display/io.cpp: DISPSTAT / VCOUNT ----
	public uint8 ReadIO(uint32 address)
	{
		switch (address)
		{
		case 0x0400'0004: // DISPSTAT
			return (uint8)((mVblank ? 1U : 0U) | (mHblank ? 2U : 0U) | (mVcoincidence ? 4U : 0U)
				| (mIrqVblank ? 8U : 0U) | (mIrqHblank ? 16U : 0U) | (mIrqVcoincidence ? 32U : 0U));
		case 0x0400'0005:
			return (uint8)mVcompare;
		case 0x0400'0006: // VCOUNT
			return (uint8)(mVcounter >> 0);
		case 0x0400'0007:
			return (uint8)(mVcounter >> 8);
		}
		return (uint8)(mGba.mCpu.mMdr >> (int)(8 * (address & 3)));
	}

	public void WriteIO(uint32 address, uint8 data)
	{
		switch (address)
		{
		case 0x0400'0004:
			mIrqVblank = ((data >> 3) & 1) != 0;
			mIrqHblank = ((data >> 4) & 1) != 0;
			mIrqVcoincidence = ((data >> 5) & 1) != 0;
		case 0x0400'0005:
			mVcompare = data;
		}
	}
}

class Gba
{
	public static readonly double Frequency = 16.0 * 1024.0 * 1024.0;

	public Scheduler mSched = new .() ~ delete _;
	public Bus mBus;
	public Bios mBios;
	public GbaCpu mCpu;
	public Ppu mPpu;
	public Apu mApu;
	public Display mDisplay;
	public Player mPlayer;
	public Cartridge mCart;
	public Keys mKeys = new .() ~ delete _;
	public int32 mFrames;
	public uint64 mInstrCount;
	public int32 mTraceFrom = -1;
	public int32 mTraceLeft;
	public uint32 mTraceR1Lo;
	public uint32 mTraceR1Hi;
	public uint32 mTracePc;
	public bool mTraceStarted;
	public uint32 mCountPc;
	public int32 mCountHits;

	public this()
	{
		mSched.InitHost();
		mCpu = new GbaCpu(this);
		mBus = new Bus(mCpu);
		mBios = new Bios(this);
		mPpu = new Ppu(this);
		mApu = new Apu(this);
		mDisplay = new Display(this);
		mPlayer = new Player(this);
		mCart = new Cartridge(this);
	}

	public ~this()
	{
		delete mCart;
		delete mPlayer;
		delete mDisplay;
		delete mApu;
		delete mPpu;
		delete mBios;
		delete mBus;
		delete mCpu;
	}

	public void PollControls() { mKeys.Poll(); }

	// System::power(): the order creates the threads, and the creation order decides the scheduler IDs:
	// player 0, cpu 1, ppu 2, apu 3, display 4 (and the cartridge RTC 5 when present).
	public void Power()
	{
		mSched.Reset();
		mBus.Power();
		mPlayer.Power();
		mCpu.Power(mBus);
		mPpu.Power(mBus);
		mApu.Power(mBus);
		mDisplay.Power(mBus);
		mCart.Power();
		mSched.Power(mCpu.mThread);
	}

	public void RunFrame()
	{
		mSched.Enter();
	}
}
