// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Literal port of ares/n64/cic (cic.cpp, commands.cpp, io.cpp): the CIC-NUS security chip as seen by the PIF HLE.
using System;

namespace BeefEmu.N64;

class Cic
{
	// enum State
	public const uint32 BootRegion = 0, BootSeed = 1, BootChecksum = 2, Run = 3, Challenge = 4, Dead = 5;

	N64System mSys;

	// fifo: nall::queue<n1> (dynamic ring buffer, 32*4 bits); read() on an empty queue is unchecked like in ares
	bool[128] mBits;
	int32 mFifoSize;
	uint32 mFifoRead, mFifoWrite;

	public uint8 mSeed;
	public uint64 mChecksum; // n48 ipl2 checksum
	public bool mDD64;       // type
	public bool mPal;        // region
	public bool mRealChallenge;
	public uint32 mState;
	public String mModel = new .() ~ delete _;

	public this(N64System sys) { mSys = sys; }

	// cic.cpp: power()
	public void Power(StringView model)
	{
		mModel.Set(model);
		mDD64 = false;
		mRealChallenge = false;
		mSeed = 0; mChecksum = 0; mPal = false;

		if (model == "CIC-NUS-5101") { mPal = false; mSeed = 0xac; mChecksum = 0x93e983a8f152UL; }
		if (model == "CIC-NUS-6101") { mPal = false; mSeed = 0x3f; mChecksum = 0x45cc73ee317aUL; }
		if (model == "CIC-NUS-6102") { mPal = false; mSeed = 0x3f; mChecksum = 0xa536c0f1d859UL; }
		if (model == "CIC-NUS-7101") { mPal = true; mSeed = 0x3f; mChecksum = 0xa536c0f1d859UL; }
		if (model == "CIC-NUS-7102") { mPal = true; mSeed = 0x3f; mChecksum = 0x44160ec5d9afUL; }
		if (model == "CIC-NUS-6103") { mPal = false; mSeed = 0x78; mChecksum = 0x586fd4709867UL; }
		if (model == "CIC-NUS-7103") { mPal = true; mSeed = 0x78; mChecksum = 0x586fd4709867UL; }
		if (model == "CIC-NUS-6105") { mPal = false; mSeed = 0x91; mChecksum = 0x8618a45bc2d3UL; mRealChallenge = true; }
		if (model == "CIC-NUS-7105") { mPal = true; mSeed = 0x91; mChecksum = 0x8618a45bc2d3UL; mRealChallenge = true; }
		if (model == "CIC-NUS-6106") { mPal = false; mSeed = 0x85; mChecksum = 0x2bbad4e6eb74UL; }
		if (model == "CIC-NUS-7106") { mPal = true; mSeed = 0x85; mChecksum = 0x2bbad4e6eb74UL; }
		if (model == "CIC-NUS-8303") { mPal = false; mSeed = 0xdd; mChecksum = 0x32b294e2ab90UL; mDD64 = true; }
		if (model == "CIC-NUS-8401") { mPal = false; mSeed = 0xdd; mChecksum = 0x6ee8d9e84970UL; mDD64 = true; }
		if (model == "CIC-NUS-5167") { mPal = false; mSeed = 0xdd; mChecksum = 0x083c6c77e0b1UL; }
		if (model == "CIC-NUS-DDUS") { mPal = false; mSeed = 0xde; mChecksum = 0x05ba2ef0a5f1UL; mDD64 = true; }
		mState = BootRegion;
		FifoReset();
	}

	void FifoReset()
	{
		for (int i < 128) mBits[i] = false;
		mFifoSize = 0;
		mFifoRead = 0;
		mFifoWrite = 0;
	}

	bool FifoEmpty => mFifoSize == 0;
	uint32 FifoSize => (uint32)mFifoSize;

	void FifoWrite(bool data)
	{
		mBits[mFifoWrite++] = data;
		if (mFifoWrite >= 128) mFifoWrite = 0;
		mFifoSize++;
	}

	bool FifoRead()
	{
		bool value = mBits[mFifoRead++];
		if (mFifoRead >= 128) mFifoRead = 0;
		mFifoSize--;
		return value;
	}

	void FifoWriteNibble(uint32 data)
	{
		FifoWrite((data >> 3 & 1) != 0);
		FifoWrite((data >> 2 & 1) != 0);
		FifoWrite((data >> 1 & 1) != 0);
		FifoWrite((data >> 0 & 1) != 0);
	}

	uint32 FifoReadNibble()
	{
		uint32 data = 0;
		if (FifoRead()) data |= 8;
		if (FifoRead()) data |= 4;
		if (FifoRead()) data |= 2;
		if (FifoRead()) data |= 1;
		return data;
	}

	static void Scramble(uint8* buf, int size)
	{
		for (int i = 1; i < size; i++) buf[i] = (uint8)((buf[i] + buf[i - 1] + 1) & 0xf);
	}

	public void Poll()
	{
		if (mState == BootRegion)
		{
			FifoWrite(mDD64);
			FifoWrite(mPal);
			FifoWrite(false);
			FifoWrite(true);
			mState = BootSeed;
			return;
		}

		if (mState == BootSeed)
		{
			uint8[6] buf = ?;
			buf[0] = 0xB;
			buf[1] = 0x5;
			buf[2] = mSeed >> 4;
			buf[3] = mSeed & 0xf;
			buf[4] = mSeed >> 4;
			buf[5] = mSeed & 0xf;
			for (int i < 2) Scramble(&buf[0], 6);
			for (int i < 6) FifoWriteNibble(buf[i]);
			mState = BootChecksum;
			return;
		}

		if (mState == BootChecksum)
		{
			uint8[16] buf = ?;
			buf[0] = 0x4; // true random
			buf[1] = 0x7;
			buf[2] = 0xA;
			buf[3] = 0x1;
			for (int i < 12) buf[i + 4] = (uint8)((mChecksum >> (44 - i * 4)) & 0xf);
			for (int i < 4) Scramble(&buf[0], 16);
			for (int i < 16) FifoWriteNibble(buf[i]);
			mState = Run;
			return;
		}

		if (mState == Run && FifoSize >= 2)
		{
			uint32 cmd = 0;
			if (FifoRead()) cmd |= 2;
			if (FifoRead()) cmd |= 1;
			if (cmd == 0) { CmdCompare(); return; }
			if (cmd == 1) { CmdDie(); return; }
			if (cmd == 2) { CmdChallenge(); return; }
			if (cmd == 3) { CmdReset(); return; }
			return;
		}

		if (mState == Challenge)
		{
			CmdChallenge();
			return;
		}

		if (mState == Dead) return;
	}

	// commands.cpp
	void CmdCompare() {}

	void DoChallenge(uint8* mem)
	{
		if (!mRealChallenge)
		{
			for (int address < 30) mem[address] = (uint8)(~mem[address] & 0xf);
			return;
		}

		// CIC-NUS-6105 anti-piracy challenge
		uint8[32] lut = .(
			0x4, 0x7, 0xa, 0x7, 0xe, 0x5, 0xe, 0x1,
			0xc, 0xf, 0x8, 0xf, 0x6, 0x3, 0x6, 0x9,
			0x4, 0x1, 0xa, 0x7, 0xe, 0x5, 0xe, 0x1,
			0xc, 0x9, 0x8, 0x5, 0x6, 0x3, 0xc, 0x9);

		uint32 key = 0xb;
		uint32 sel = 0;
		for (int address < 30)
		{
			uint32 data = (key + 5 * (uint32)mem[address]) & 0xf;
			mem[address] = (uint8)data;
			key = lut[(sel << 4) | data];
			uint32 mod = data >> 3;
			uint32 mag = data & 7;
			if (mod != 0) mag = ~mag & 7;
			if (mag % 3 != 1) mod = mod == 0 ? 1U : 0U;
			if (sel != 0)
			{
				if (data == 0x1 || data == 0x9) mod = 1;
				if (data == 0xb || data == 0xe) mod = 0;
			}
			sel = mod;
		}
	}

	void CmdChallenge()
	{
		if (mState == Run)
		{
			FifoWriteNibble(0xa);
			FifoWriteNibble(0xa);
			mState = Challenge;
		}
		if (mState == Challenge && FifoSize == 30 * 4)
		{
			uint8[30] data = ?;
			for (int i < 30) data[i] = (uint8)FifoReadNibble();
			DoChallenge(&data[0]);
			FifoWrite(false); // write 0 bit
			for (int i < 30) FifoWriteNibble(data[i]);
			mState = Run;
		}
	}

	void CmdDie()
	{
		mSys.Unusual("[CIC::cmdDie] die command received by PIF");
		mState = Dead;
	}

	void CmdReset()
	{
		mSys.Unusual("[CIC::cmdReset] unimplemented");
	}

	// io.cpp
	public bool ReadBit()
	{
		if (FifoEmpty) Poll();
		return FifoRead();
	}

	public uint32 ReadNibble()
	{
		if (FifoEmpty) Poll();
		return FifoReadNibble();
	}

	public void WriteBit(bool data)
	{
		FifoWrite(data);
		Poll();
	}

	public void WriteNibble(uint32 data)
	{
		FifoWriteNibble(data);
		Poll();
	}
}
