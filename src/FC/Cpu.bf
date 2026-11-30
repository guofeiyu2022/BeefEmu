// Ported from ares (ISC license), ares/fc/cpu/{cpu,memory,timing}.cpp
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.FC;

class Cpu : Mos6502
{
	Famicom mSys;
	public ByteMem mRam = new .() ~ delete _;

	// struct IO
	public bool mInterruptPending;
	public bool mResetPending;
	public bool mNmiPending;
	public bool mNmiLine;
	public bool mIrqLine;
	public bool mApuLine;
	public bool mOddCycle;
	public bool mDmcDMAPending;
	public bool mDmcDummyRead;
	public bool mOamDMAPending;
	public uint8 mOamDMAPage;
	public uint8 mOpenBus;
	public bool mRwLine;
	public uint64 mCycles; // CPU cycles since power (for nestest-style traces)

	uint32 Rate => mSys.mCpuDivider;

	public this(Famicom sys)
	{
		mSys = sys;
		mRam.Allocate(2048);
	}

	public void Power(bool reset)
	{
		BCD = false;
		if (!reset) PowerCore();

		if (!reset)
			mRam.Fill(0xff);

		mInterruptPending = false;
		mResetPending = false;
		mNmiPending = false;
		mNmiLine = false;
		mIrqLine = false;
		mApuLine = false;
		mOddCycle = false;
		mDmcDMAPending = false;
		mDmcDummyRead = false;
		mOamDMAPending = false;
		mOamDMAPage = 0;
		mOpenBus = 0;
		mRwLine = false;

		mResetPending = true;
		mInterruptPending = true;
	}

	public void Main()
	{
		if (mInterruptPending)
		{
			if (mResetPending)
			{
				Reset();
				mResetPending = false;
			}
			else if (mNmiPending)
			{
				Interrupt();
			}
			else
			{
				Interrupt();
			}
		}

		Instruction();
	}

	void Step()
	{
		mOddCycle = !mOddCycle;
		mCycles++;
		mSys.mClkCpu += Rate;
		mSys.Synchronize();
	}

	// ---- memory.cpp -------------------------------------------------------------------------
	//$0000-07ff = RAM (2KB)
	//$0800-1fff = RAM (mirror)
	//$2000-2007 = PPU
	//$2008-3fff = PPU (mirror)
	//$4000-4017 = APU + I/O
	//$4018-ffff = Cartridge

	uint8 ReadBus(uint16 address)
	{
		uint8 data = mSys.mCart.ReadPrg(address, mOpenBus);
		if (address <= 0x1fff) return mRam.Read(address);
		if (address <= 0x3fff) return mSys.mPpu.ReadIO(address);
		if (address <= 0x4017) return ReadIO(address);
		return data;
	}

	void WriteBus(uint16 address, uint8 data)
	{
		mSys.mCart.WritePrg(address, data);
		if (address <= 0x1fff) { mRam.Write(address, data); return; }
		if (address <= 0x3fff) { mSys.mPpu.WriteIO(address, data); return; }
		if (address <= 0x4017) { WriteIO(address, data); return; }
	}

	uint8 ReadIO(uint16 address)
	{
		uint8 data = mOpenBus;

		switch (address)
		{
		case 0x4016:
			{
				uint8 port1 = mSys.mPad1.Data();
				// bit1 (expansion port) and bit2 (microphone) are 0
				data = (uint8)((data & 0xe0) | (port1 & 1) | (((port1 >> 1) & 1) << 3) | (((port1 >> 2) & 1) << 4));
				return data;
			}
		case 0x4017:
			{
				uint8 port2 = mSys.mPad2.Data();
				data = (uint8)((data & 0xe0) | (port2 & 1) | (((port2 >> 1) & 1) << 3) | (((port2 >> 2) & 1) << 4));
				return data;
			}
		}

		return mSys.mApu.ReadIO(address);
	}

	void WriteIO(uint16 address, uint8 data)
	{
		switch (address)
		{
		case 0x4014:
			mOamDMAPage = data;
			mOamDMAPending = true;
			return;
		case 0x4016:
			mSys.mPad1.Latch((data & 1) != 0);
			mSys.mPad2.Latch((data & 1) != 0);
			return;
		}

		mSys.mApu.WriteIO(address, data);
	}

	// ---- timing.cpp -------------------------------------------------------------------------

	protected override uint8 Read(uint16 address)
	{
		if (mOamDMAPending || mDmcDMAPending)
			Dma(address);

		uint8 data = ReadBus(address);
		if (address != 0x4015) mOpenBus = data;
		Step();
		return data;
	}

	protected override void Write(uint16 address, uint8 data)
	{
		mRwLine = true;
		WriteBus(address, data);
		mOpenBus = data;
		Step();
		mRwLine = false;
	}

	protected override void LastCycle()
	{
		mInterruptPending = IrqPending() | mNmiPending;
	}

	protected override void CancelNmi()
	{
		mInterruptPending = IrqPending();
	}

	protected override void DelayIrq()
	{
		mInterruptPending = mNmiPending;
	}

	protected override bool IrqPending()
	{
		return (mIrqLine | mApuLine) & !I;
	}

	protected override void Nmi(ref uint16 vector)
	{
		if (mNmiPending)
		{
			mNmiPending = false;
			vector = 0xfffa;
		}
	}

	public void DmcDMAPending()
	{
		mDmcDMAPending = true;
		mDmcDummyRead = false;
	}

	void Dma(uint16 address)
	{
		bool oamWriteReady = false;
		uint8 oamCounter = 0;
		bool skipDummyReads = (address == 0x4016 || address == 0x4017);

		// halt read
		mOpenBus = ReadBus(address);
		Step();

		while (mDmcDMAPending || mOamDMAPending)
		{
			if (mOddCycle)
			{
				// put_cycle
				if (mOamDMAPending && oamWriteReady)
				{
					// oam write
					WriteBus(0x2004, mOpenBus);
					Step();

					oamWriteReady = false;
					oamCounter++;
					if (oamCounter == 0)
						mOamDMAPending = false;
				}
				else
				{
					// oam (re)alignment cycle
					// dmc alignment cycle
					mDmcDummyRead = true;

					if (!skipDummyReads)
						mOpenBus = ReadBus(address);
					Step();
				}
			}
			else
			{
				// get_cycle
				if (mDmcDMAPending && mDmcDummyRead)
				{
					// dmc read
					mOpenBus = ReadBus(mSys.mApu.mDmc.DmaAddress());
					Step();

					mSys.mApu.mDmc.SetDMABuffer(mOpenBus);
					mDmcDMAPending = false;
				}
				else if (mOamDMAPending)
				{
					if (mDmcDMAPending)
						mDmcDummyRead = true;

					// oam read
					mOpenBus = ReadBus((uint16)(((uint32)mOamDMAPage << 8) | oamCounter));
					Step();

					oamWriteReady = true;
				}
				else
				{
					mDmcDummyRead = true;

					// dmc dummy read cycle
					if (!skipDummyReads)
						mOpenBus = ReadBus(address);
					Step();
				}
			}
		}
	}

	public void NmiLine(bool line)
	{
		//edge-sensitive (0->1)
		if (!mNmiLine && line) mNmiPending = true;
		mNmiLine = line;
	}

	public void IrqLine(bool line)
	{
		//level-sensitive
		mIrqLine = line;
	}

	public void ApuLine(bool line)
	{
		//level-sensitive
		mApuLine = line;
	}
}
