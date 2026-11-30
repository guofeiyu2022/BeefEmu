// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Minimal port of ares/n64/controller/gamepad/gamepad.cpp (Gamepad::comm / Gamepad::read): a standard controller
// without pak. Controller pak / rumble / transfer pak are not ported (reads of the pak area behave as "no pak").
using System;

namespace BeefEmu.N64;

// Buttons as the joybus reports them (ares Gamepad::read bit layout)
struct N64Pad
{
	public bool up, down, left, right, a, b, z, start, l, r;
	public bool cUp, cDown, cLeft, cRight;
	public int8 x, y; // stick, -85..85
}

class Gamepad
{
	N64System mSys;
	public N64Pad mPad;
	public bool mPakDetectLatched;

	public this(N64System sys) { mSys = sys; }

	// Returns the 2-bit status (bit0 valid, bit1 over)
	public uint32 Comm(uint32 send, uint32 recv, uint8* input, uint8* output)
	{
		bool valid = false;
		bool over = false;

		// status
		if (input[0] == 0x00 || input[0] == 0xff)
		{
			output[0] = 0x05; // 0x05 = gamepad; 0x02 = mouse
			output[1] = 0x00;
			output[2] = 0x02; // 0x02 = pak absent
			mPakDetectLatched = false;
			valid = true;
		}

		// read controller state
		if (input[0] == 0x01)
		{
			uint32 data = ReadButtons();
			output[0] = (uint8)(data >> 24);
			output[1] = (uint8)(data >> 16);
			output[2] = (uint8)(data >> 8);
			output[3] = (uint8)(data >> 0);
			over = recv > 4;
			valid = true;
		}

		// read pak (no pak present)
		if (input[0] == 0x02 && send >= 3 && recv >= 1)
		{
			uint32 n = Math.Min(recv, 33U);
			for (uint32 i = 0; i < n; i++) output[i] = 0x00;
			valid = true; // address CRC / no pak
			if (recv >= 33)
			{
				output[32] = mSys.mPif.DataCRC(output);
				output[32] ^= 0xFF; // data_crc_no_pak
			}
		}

		// write pak (no pak present)
		if (input[0] == 0x03 && send >= 4 && recv >= 1)
		{
			uint32 sendDataLen = Math.Min((uint32)(send - 3), 32U);
			valid = true;
			output[0] = 0x00;
			if (sendDataLen == 32) output[0] = mSys.mPif.DataCRC(&input[3]);
			output[0] ^= 0xFF;
		}

		uint32 status = 0;
		if (valid) status |= 1;
		if (over) status |= 2;
		return status;
	}

	// Gamepad::read(): the controller word. ares packs data.byte(0)=Y, byte(1)=X into the low 16 bits
	// and the buttons into bits 16..31, then sends the 32-bit value big-endian.
	uint32 ReadButtons()
	{
		let p = ref mPad;
		uint32 data = 0;
		data |= (uint32)(uint8)(int8)(-(int32)p.y);
		data |= (uint32)(uint8)p.x << 8;
		if (p.cRight) data |= 1 << 16;
		if (p.cLeft) data |= 1 << 17;
		if (p.cDown) data |= 1 << 18;
		if (p.cUp) data |= 1 << 19;
		if (p.r) data |= 1 << 20;
		if (p.l) data |= 1 << 21;
		if (p.right && !p.left) data |= 1 << 24;
		if (p.left && !p.right) data |= 1 << 25;
		if (p.down && !p.up) data |= 1 << 26;
		if (p.up && !p.down) data |= 1 << 27;
		if (p.start) data |= 1 << 28;
		if (p.z) data |= 1 << 29;
		if (p.b) data |= 1 << 30;
		if (p.a) data |= 1 << 31;

		// when L+R+Start are pressed: the X/Y axes are zeroed, RST is set, and Start is cleared
		if (p.l && p.r && p.start)
		{
			data &= ~0xffffU;
			data |= 1 << 23;
			data &= ~(1U << 28);
		}
		return data;
	}
}
