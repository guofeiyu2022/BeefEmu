// Ported from ares (ISC license), ares/gb/{gb.hpp,system/*,bus/*}
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.GB;

// ares System::Controls: button state plus the "opposite directions" latches
class GbControls
{
	public bool up, down, left, right, b, a, select, start;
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

// The whole Game Boy / Game Boy Color: DMG or CGB hardware chosen from the cartridge header.
// No boot ROM: Power() ends in the documented state at PC=$0100 (Pan Docs, Power-Up Sequence).
class Gb
{
	public bool mCgb;
	public bool mFrameDone;
	public GbCpu mCpu;
	public GbPpu mPpu;
	public GbApu mApu;
	public GbCart mCart;
	public GbControls mControls = new .() ~ delete _;

	public this()
	{
		mCpu = new .(this);
		mPpu = new .(this);
		mApu = new .(this);
		mCart = new .(this);
		mCpu.Link();
		mPpu.mCpu = mCpu;
		mApu.mCpu = mCpu;
		mCart.mCpu = mCpu;
	}

	public ~this()
	{
		delete mCpu;
		delete mPpu;
		delete mApu;
		delete mCart;
	}

	public bool LoadRom(Span<uint8> rom, String error)
	{
		if (!mCart.LoadRom(rom, error)) return false;
		mCgb = mCart.mInfo.cgb;
		return true;
	}

	public void Power()
	{
		mCart.Power();
		mCpu.Power();
		mPpu.Power();
		mApu.Power();
		// scheduler.power(): thread clocks start at their unique ID
		mCart.mTh.clock = mCart.mTh.uniqueID;
		mCpu.mTh.clock = mCpu.mTh.uniqueID;
		mPpu.mTh.clock = mPpu.mTh.uniqueID;
		mApu.mTh.clock = mApu.mTh.uniqueID;
		mFrameDone = false;
		PostBoot();
	}

	// register / IO / memory state a boot ROM leaves behind (Pan Docs "Power Up Sequence")
	void PostBoot()
	{
		let c = mCpu;
		c.mPc = 0x0100;
		c.mSp = 0xfffe;
		if (!mCgb)
		{
			c.AF = 0x01b0;
			c.BC = 0x0013;
			c.DE = 0x00d8;
			c.HL = 0x014d;
			c.mStatus.div = 0xabcc; // DIV = $AB
			c.mStatus.serialSpeed = false;
		}
		else
		{
			c.AF = 0x1180;
			c.BC = 0x0000;
			c.DE = 0xff56;
			c.HL = 0x000d;
			c.mStatus.div = 0x2800;
			c.mStatus.cgbMode = true;
			c.mStatus.speedDouble = false;
			c.mStatus.wramBank = 1;
		}
		c.mStatus.joyp = 0xf;
		c.mStatus.p14 = false; // P1 = $CF
		c.mStatus.p15 = false;
		c.mStatus.interruptFlag = 0x01; // IF = $E1
		c.mStatus.interruptEnable = 0;
		c.mStatus.timerClock = 0; // TAC = $F8
		c.mStatus.timerEnable = false;

		let p = mPpu;
		p.mStatus.bgEnable = true; // LCDC = $91
		p.mStatus.bgTiledataSelect = true;
		p.mStatus.displayEnable = true;
		p.mBgp[0] = 0; p.mBgp[1] = 3; p.mBgp[2] = 3; p.mBgp[3] = 3; // BGP = $FC
		p.mStatus.dmaBank = mCgb ? 0x00 : 0xff;
		if (mCgb)
			for (int i < 32) { p.mBgpd[i] = 0x7fff; p.mObpd[i] = 0x7fff; }
		p.PostBootStart();

		let a = mApu;
		a.seqEnable = true; // NR52 = $F1 (the boot melody's channel is left silent)
		a.seqLeftVolume = 7; a.seqRightVolume = 7; // NR50 = $77
		a.seqLeftCh[0] = true; a.seqLeftCh[1] = true; a.seqLeftCh[2] = true; a.seqLeftCh[3] = true; // NR51 = $F3
		a.seqRightCh[0] = true; a.seqRightCh[1] = true;
		a.mSquare1.duty = 2; a.mSquare1.length = 1; // NR11 = $BF
		a.mSquare1.envelopeVolume = 15; a.mSquare1.envelopeFrequency = 3; // NR12 = $F3
		a.mSquare1.frequency = 0x7ff; // NR13 = $FF
		a.mSquare2.length = 1; // NR21 = $3F
		a.mSquare2.frequency = 0x7ff;
		a.mWave.length = 1;
		a.mWave.frequency = 0x7ff;
		a.mNoise.length = 1; // NR41 = $FF -> 64-63
	}

	public void RunFrame()
	{
		mFrameDone = false;
		while (!mFrameDone) mCpu.Main();

		// subtract the minimum time from all threads to prevent clock overflow
		uint64 reduce = Math.Min(Math.Min(mCart.mTh.clock - mCart.mTh.uniqueID, mCpu.mTh.clock - mCpu.mTh.uniqueID),
			Math.Min(mPpu.mTh.clock - mPpu.mTh.uniqueID, mApu.mTh.clock - mApu.mTh.uniqueID));
		mCart.mTh.clock -= reduce;
		mCpu.mTh.clock -= reduce;
		mPpu.mTh.clock -= reduce;
		mApu.mTh.clock -= reduce;
	}

	// ---- bus.cpp: the read/write the CPU does at cycle 2 (and cycle 4 for a few registers) -------------

	public uint8 BusRead(uint32 address)
	{
		if (address < 0x8000) return mCart.Read(address, 0xff);
		if (address < 0xa000) return mPpu.ReadIO(address, 0xff);
		if (address < 0xc000) return mCart.Read(address, 0xff);
		if (address < 0xfe00) return mCpu.ReadIO(address, 0xff);
		if (address < 0xfea0) return mPpu.ReadIO(address, 0xff);
		if (address < 0xff00) return 0xff;
		if (address >= 0xff80) return mCpu.ReadIO(address, 0xff);

		uint8 d = 0xff;
		d &= mCpu.ReadIO(address, d);
		d &= mApu.ReadIO(address, d);
		d &= mPpu.ReadIO(address, d);
		return d;
	}

	public void BusWrite2(uint32 address, uint8 data)
	{
		if (address < 0x8000) { mCart.Write(address, data); return; }
		if (address < 0xa000) { mPpu.WriteIO(2, address, data); return; }
		if (address < 0xc000) { mCart.Write(address, data); return; }
		if (address < 0xfe00) { mCpu.WriteIO(address, data); return; }
		if (address < 0xfea0) { mPpu.WriteIO(2, address, data); return; }
		if (address < 0xff00) return;
		if (address >= 0xff80) { mCpu.WriteIO(address, data); return; }
		mCpu.WriteIO(address, data);
		mApu.WriteIO(2, address, data);
		mPpu.WriteIO(2, address, data);
	}

	public void BusWrite4(uint32 address, uint8 data)
	{
		if (address >= 0xff10 && address <= 0xff26) mApu.WriteIO(4, address, data);
		else if (address == 0xff40 || address == 0xff41) mPpu.WriteIO(4, address, data);
	}

	public void BusWrite(uint32 address, uint8 data)
	{
		BusWrite2(address, data);
		BusWrite4(address, data);
	}
}
