// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Literal port of ares/n64/pif (pif.cpp, hle.cpp, io.cpp): PIF-NUS HLE (CIC handshake + joybus).
using System;

namespace BeefEmu.N64;

class Pif
{
	// enum State
	public const uint32 Init = 0, WaitLockout = 1, WaitGetChecksum = 2, WaitCheckChecksum = 3, WaitTerminateBoot = 4, Run = 5, Error = 6;

	N64System mSys;
	public int64 mClock; // Thread::clock

	// rom: Memory::Readable (0x7c0 bytes, filled with ~0, no PIF ROM is loaded); ram: Memory::Writable 0x40 bytes
	uint8[0x40] mRam;
	public uint32 mState;

	// struct Intram
	public uint8[3] mOsInfo;
	public uint8[6] mCpuChecksum;
	public uint8[6] mCicChecksum;
	public int32 mBootTimeout;
	uint8[5] mJoyAddress;
	bool[5] mJoySkip;
	bool[5] mJoyReset;

	bool mRomLockout;
	public bool mResetEnabled;

	public this(N64System sys) { mSys = sys; }

	public void Step(uint32 clocks) { mClock += clocks; }

	public void Main()
	{
		while (mClock < 0)
		{
			MainHle();
		}
	}

	// pif.cpp: power()
	public void Power()
	{
		mClock = 0;
		for (int i < 0x40) mRam[i] = 0;
		mRomLockout = false;
		mResetEnabled = false;
		for (int i < 3) mOsInfo[i] = 0;
		for (int i < 6) { mCpuChecksum[i] = 0; mCicChecksum[i] = 0; }
		mBootTimeout = 0;
		for (int i < 5) { mJoyAddress[i] = 0; mJoySkip[i] = false; mJoyReset[i] = false; }
		mState = Init;
	}

	public uint32 EstimateTiming()
	{
		uint32 cycles = 13600;
		uint32 shortCmds = 0;

		uint32 offset = 0;
		uint32 channel = 0;
		while (offset < 64 && channel < 5)
		{
			uint32 send = RamReadByte(offset++);
			if (send == 0xfe) { shortCmds++; break; } // end of packets
			if (send == 0x00) { shortCmds++; channel++; continue; }
			if (send == 0xfd) { shortCmds++; channel++; continue; } // channel reset
			if (send == 0xff) { shortCmds++; continue; } // alignment padding

			uint32 recv = RamReadByte(offset++);

			// clear flags from lengths
			send &= 0x3f;
			recv &= 0x3f;
			offset += send;
			offset += recv;

			if (channel < 4)
			{
				if (mSys.GetController((int)channel) != null)
					cycles += 22000;
				else
					cycles += 18000;
			}
			else
			{
				// accessories(TBD)
				cycles += 20000;
			}

			channel++;
		}

		cycles += 1420 * shortCmds;
		return cycles;
	}

	// ---- PIF RAM (Memory::Writable of 0x40 bytes) ----
	public uint32 RamReadByte(uint32 address) => mRam[address & 0x3f];
	public void RamWriteByte(uint32 address, uint32 value) { mRam[address & 0x3f] = (uint8)value; }

	public uint32 RamReadWord(uint32 address)
	{
		let a = address & 0x3c;
		return (uint32)mRam[a] << 24 | (uint32)mRam[a + 1] << 16 | (uint32)mRam[a + 2] << 8 | mRam[a + 3];
	}

	public void RamWriteWord(uint32 address, uint32 value)
	{
		let a = address & 0x3c;
		mRam[a] = (uint8)(value >> 24);
		mRam[a + 1] = (uint8)(value >> 16);
		mRam[a + 2] = (uint8)(value >> 8);
		mRam[a + 3] = (uint8)value;
	}

	// ---- io.cpp ----
	uint32 ReadInt(uint32 addressIn)
	{
		let address = addressIn & 0x7ff;
		if (address <= 0x7bf)
		{
			if (mRomLockout) return 0;
			return 0xffff'ffff; // empty ROM
		}
		return RamReadWord(address);
	}

	void WriteInt(uint32 addressIn, uint32 data)
	{
		let address = addressIn & 0x7ff;
		if (address <= 0x7bf)
		{
			return; // Memory::Readable::write is a no-op
		}
		RamWriteWord(address, data);
	}

	// SI<PIF>::read<Word> / write<Word> (si.cpp calls these for the 0x1fc00000 window)
	public uint32 ReadWord(uint32 address)
	{
		IntA(false, false);
		return ReadInt(address);
	}

	public void WriteWord(uint32 address, uint32 data)
	{
		WriteInt(address, data);
		IntA(true, false);
		MainHle();
	}

	public void DmaRead(uint32 address, uint32 ramAddress)
	{
		IntA(false, true);
		for (uint32 offset = 0; offset < 64; offset += 4)
		{
			uint32 data = ReadInt(address + offset);
			mSys.mRdram.Write(Sz.Word, ramAddress + offset, data, .SI_DMA);
		}
	}

	public void DmaWrite(uint32 address, uint32 ramAddress)
	{
		for (uint32 offset = 0; offset < 64; offset += 4)
		{
			uint32 data = (uint32)mSys.mRdram.Read(Sz.Word, ramAddress + offset, .SI_DMA);
			WriteInt(address + offset, data);
		}
		IntA(true, true);
		MainHle();
	}

	// ---- hle.cpp ----
	public uint32 AddressCRC(uint32 addressIn)
	{
		uint32 crc = 0;
		var address = addressIn & 0xffff;
		for (int i < 16)
		{
			uint32 xor_ = (crc & 0x10) != 0 ? 0x15U : 0x00U;
			crc = (crc << 1) & 0x1f;
			if ((address & 0x8000) != 0) crc |= 1;
			address = (address << 1) & 0xffff;
			crc ^= xor_;
		}
		return crc;
	}

	// data: 32 bytes
	public uint8 DataCRC(uint8* data)
	{
		uint32 crc = 0;
		for (int i < 33)
		{
			for (int j = 7; j >= 0; j--)
			{
				uint32 xor_ = (crc & 0x80) != 0 ? 0x85U : 0x00U;
				crc = (crc << 1) & 0xff;
				if (i < 32)
				{
					if ((data[i] & (1 << j)) != 0) crc |= 1;
				}
				crc ^= xor_;
			}
		}
		return (uint8)crc;
	}

	static void Descramble(uint8* buf, int size)
	{
		for (int i = size - 1; i > 0; i--) buf[i] = (uint8)((buf[i] - (buf[i - 1] + 1)) & 0xf);
	}

	public uint32 RamReadCommand() => mRam[0x3f];
	public void RamWriteCommand(uint32 val) { mRam[0x3f] = (uint8)val; }

	void MemSwap(uint32 address, ref uint8 val)
	{
		uint8 data = mRam[address & 0x3f];
		mRam[address & 0x3f] = val;
		val = data;
	}

	void MemSwapSecrets()
	{
		for (uint32 i < 3) MemSwap(0x25 + i, ref mOsInfo[i]);
		for (uint32 i < 6) MemSwap(0x32 + i, ref mCpuChecksum[i]);
	}

	// intA(dir, size): dir false = Read, true = Write; size false = Size4, true = Size64
	void IntA(bool write, bool size64)
	{
		if (!write)
		{
			if (size64)
			{
				if ((RamReadCommand() & 0x02) != 0)
				{
					Challenge();
					return;
				}
				JoyRun();
				return;
			}
		}
		if (write)
		{
			if ((RamReadCommand() & 0x01) != 0)
			{
				RamWriteCommand(RamReadCommand() & ~0x01U);
				JoyInit();
				JoyParse();
				return;
			}
			return;
		}
	}

	void JoyInit()
	{
		for (int i < 5)
		{
			mJoySkip[i] = true;
			mJoyReset[i] = false;
		}
	}

	void JoyParse()
	{
		uint32 offset = 0;
		uint32 channel = 0; // n3: 0-5
		while (channel < 5 && offset < 64)
		{
			uint32 send = RamReadByte(offset++);
			if (send == 0xfe) break;    // end of packets
			if (send == 0xff) continue; // alignment padding
			if (send == 0x00) { channel = (channel + 1) & 7; continue; } // channel skip
			if (send == 0xfd) // channel reset
			{
				mJoyReset[channel] = true;
				channel = (channel + 1) & 7;
				continue;
			}
			uint32 sendOffset = offset - 1;
			uint32 recv = RamReadByte(offset++);
			send &= 0x3f;
			recv &= 0x3f;
			offset += send + recv;
			if (offset < 64)
			{
				mJoyAddress[channel] = (uint8)sendOffset;
				mJoySkip[channel] = false;
				channel = (channel + 1) & 7;
			}
		}
	}

	void JoyRun()
	{
		for (int channel = 4; channel >= 0; channel--)
		{
			if (mJoyReset[channel])
			{
				continue; // device->reset(): nothing to reset in the minimal gamepad
			}
			if (mJoySkip[channel]) continue;

			uint32 offset = mJoyAddress[channel];
			uint32 send = RamReadByte(offset++);
			if ((send & 0x80) != 0) continue; // skip (another way to do it)
			if ((send & 0x40) != 0) continue; // reset (another way to do it)
			uint32 recvOffset = offset;
			uint32 recv = RamReadByte(offset);
			send &= 0x3f;
			recv &= 0x3f;
			RamWriteByte(offset++, recv);

			uint8[64] input = default;
			for (uint32 index < send)
			{
				input[index] = (uint8)RamReadByte(offset++);
			}
			uint8[64] output = default;
			bool valid = false;
			bool over = false;

			// controller port communication
			if (channel < 4)
			{
				let device = mSys.GetController(channel);
				if (device != null)
				{
					uint32 status = device.Comm(send, recv, &input[0], &output[0]);
					valid = (status & 1) != 0;
					over = (status & 2) != 0;
				}
			}
			// cartridge joybus communication
			if (channel == 4)
			{
				uint32 status = mSys.mCart.JoybusComm(send, recv, &input[0], &output[0]);
				valid = (status & 1) != 0;
				over = (status & 2) != 0;
			}

			if (!valid) RamWriteByte(recvOffset, 0x80 | recv);
			if (over) RamWriteByte(recvOffset, 0x40 | recv);
			if (valid)
			{
				for (uint32 index < recv)
				{
					RamWriteByte(offset++, output[index]);
				}
			}
		}
	}

	void Challenge()
	{
		let cic = mSys.mCic;
		cic.WriteBit(true); cic.WriteBit(false); // challenge command
		cic.ReadNibble(); // ignore timeout value returned by CIC (we simulate instant response)
		cic.ReadNibble(); // timeout high nibble
		for (uint32 address < 15)
		{
			uint32 data = RamReadByte(0x30 + address);
			cic.WriteNibble(data >> 4 & 0xf);
			cic.WriteNibble(data >> 0 & 0xf);
		}
		cic.ReadBit(); // ignore start bit
		for (uint32 address < 15)
		{
			uint32 data = 0;
			data |= cic.ReadNibble() << 4;
			data |= cic.ReadNibble() << 0;
			RamWriteByte(0x30 + address, data);
		}
	}

	public void MainHle()
	{
		const uint32 clocks = 10240 * 8;
		Step(clocks);
		if (mBootTimeout > 0) mBootTimeout -= (int32)clocks;

		if (mState == Run)
		{
			// cicCompare()
			return;
		}

		let cic = mSys.mCic;

		if (mState == Init)
		{
			uint32 hello = cic.ReadNibble();
			if ((hello & 3) != 1)
			{
				mSys.Unusual("[PIF::main] invalid CIC hello message");
				mState = Error;
				return;
			}
			// Accuracy::PIF::RegionLock = false: no region check
			uint32 osinfo = 0;
			osinfo |= 1 << 2;                // "version" bit (unknown, always set)
			osinfo |= (hello >> 3 & 1) << 3; // 64dd

			uint8[6] buf = ?;
			for (int i < 6) buf[i] = (uint8)cic.ReadNibble();
			for (int i < 2) Descramble(&buf[0], 6);

			mOsInfo[0] = (uint8)(buf[0] << 4 | (mOsInfo[0] & 0xf));
			mOsInfo[0] = (uint8)((mOsInfo[0] & 0xf0) | buf[1]);
			mOsInfo[1] = (uint8)(buf[2] << 4 | buf[3]);
			mOsInfo[2] = (uint8)(buf[4] << 4 | buf[5]);

			mOsInfo[0] = (uint8)((mOsInfo[0] & 0xf0) | osinfo);
			RamWriteCommand(0x00);
			MemSwapSecrets(); // show osinfo+seeds in external memory
			mState = WaitLockout;
			return;
		}

		if (mState == WaitLockout && (RamReadCommand() & 0x10) != 0)
		{
			mRomLockout = true;
			JoyInit();
			mState = WaitGetChecksum;
			return;
		}

		if (mState == WaitGetChecksum && (RamReadCommand() & 0x20) != 0)
		{
			MemSwapSecrets(); // hide osinfo+seeds, copy+hide checksum to internal memory
			RamWriteCommand(RamReadCommand() | 0x80);
			mState = WaitCheckChecksum;
			return;
		}

		if (mState == WaitCheckChecksum && (RamReadCommand() & 0x40) != 0)
		{
			if (true) // only on cold boot
			{
				uint8[16] buf = ?;
				for (int i < 16) buf[i] = (uint8)cic.ReadNibble();
				for (int i < 4) Descramble(&buf[0], 16);
				for (int i < 6)
				{
					mCicChecksum[i] = (uint8)(buf[i * 2 + 4] << 4 | buf[i * 2 + 5]);
				}
				mOsInfo[0] |= 1 << 1; // warm boot (NMI) flag (ready in case a reset is made in the future)
			}

			for (int i < 6)
			{
				uint8 data = mCpuChecksum[i];
				if (mCicChecksum[i] != data)
				{
					let msg = scope String();
					msg.AppendF("[PIF::main] invalid IPL2 checksum: {}:", cic.mModel);
					for (int k < 6) msg.AppendF("{:x2}", mCicChecksum[k]);
					msg.Append(" != cpu:");
					for (int k < 6) msg.AppendF("{:x2}", mCpuChecksum[k]);
					Console.WriteLine(msg);
					// Accuracy::PIF::IPL2Checksum = true
					mState = Error;
					return;
				}
			}
			for (int i < 6) mCpuChecksum[i] = 0;
			mState = WaitTerminateBoot;
			mBootTimeout = 6 * 187500000; // 6 seconds
			return;
		}

		if (mState == WaitTerminateBoot && (RamReadCommand() & 0x08) != 0)
		{
			RamWriteCommand(0x00);
			mResetEnabled = true;
			mState = Run;
			return;
		}

		if (mState == WaitTerminateBoot && mBootTimeout <= 0)
		{
			mSys.Unusual("[PIF::main] boot timeout: CPU has not sent the boot termination command within 5 seconds. Halting the CPU");
			mState = Error;
			return;
		}

		if (mState == Error)
		{
			mSys.mCpu.SetNmiPending(true);
			return;
		}
	}
}
