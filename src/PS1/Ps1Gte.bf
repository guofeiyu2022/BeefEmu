// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/ps1/cpu/interpreter-gte.cpp: the Geometry Transformation Engine (COP2).
using System;

namespace BeefEmu.PS1;

struct V16 { public int16 x, y, z; }
struct V32 { public int32 x, y, z; }
struct V64 { public int64 x, y, z; }
struct M16 { public V16 a, b, c; }
struct ScreenPoint { public int16 x, y; public uint16 z; }

class Gte
{
	Cpu mCpu;
	public uint32 mRemaining;
	public uint8 mCommand;

	// registers
	public M16 v;                 // VX, VY, VZ
	public uint8 rgbcR, rgbcG, rgbcB, rgbcT;
	public uint16 otz;
	public V16 ir; public int16 irT;
	public ScreenPoint[4] screen;
	public uint32[4] rgb;
	public V32 mac; public int32 macT;
	public uint32 lzcs, lzcr;
	public M16 rotation;
	public V32 translation;
	public M16 light;
	public V32 backgroundColor;
	public M16 color;
	public V32 farColor;
	public int32 ofx, ofy;
	public uint16 h;
	public int16 dqa;
	public int32 dqb;
	public int16 zsf3, zsf4;
	public uint32 flag;
	public bool lm;
	public int sf;
	uint8[257] mTable;

	// flag bits
	const int Ir0Sat = 12, Sy2Sat = 13, Sx2Sat = 14, Mac0Under = 15, Mac0Over = 16, DivOver = 17, Sz3Sat = 18, OtzSat = 18;
	const int BSat = 19, GSat = 20, RSat = 21, Ir3Sat = 22, Ir2Sat = 23, Ir1Sat = 24;
	const int Mac3Under = 25, Mac2Under = 26, Mac1Under = 27, Mac3Over = 28, Mac2Over = 29, Mac1Over = 30;

	public this(Cpu cpu) { mCpu = cpu; }

	void SetFlag(int bit) { flag |= 1U << bit; }

	public void Reset()
	{
		v = default; rgbcR = 0; rgbcG = 0; rgbcB = 0; rgbcT = 0; otz = 0;
		ir = default; irT = 0;
		for (int i < 4) screen[i] = default;
		for (int i < 4) rgb[i] = 0;
		mac = default; macT = 0; lzcs = 0; lzcr = 0;
		rotation = default; translation = default; light = default; backgroundColor = default;
		color = default; farColor = default;
		ofx = 0; ofy = 0; h = 0; dqa = 0; dqb = 0; zsf3 = 0; zsf4 = 0;
		flag = 0; lm = false; sf = 0;
		mRemaining = 0; mCommand = 0;
	}

	public void ConstructTable()
	{
		for (int n < 256)
			mTable[n] = (uint8)Math.Max(0, (0x40000 / (n + 0x100) + 1) / 2 - 0x101);
		mTable[256] = 0;
	}

	public void Wait(bool extra = false)
	{
		if (mRemaining == 0) return;
		mCpu.Step(mRemaining + 1 + (extra ? 1U : 0U));
	}

	static readonly uint8[64] Clocks = .(
		16, 15, 13, 12, 5, 18, 8, 7, 6, 5, 19, 18, 6, 5, 19, 18,
		8, 8, 8, 19, 13, 8, 44, 31, 17, 13, 8, 17, 11, 5, 14, 8,
		30, 17, 15, 14, 12, 8, 6, 5, 5, 8, 17, 13, 8, 5, 6, 18,
		23, 22, 20, 19, 17, 16, 14, 13, 11, 7, 6, 5, 18, 5, 5, 39);

	public uint32 Latency(uint32 instruction) => Clocks[instruction & 0x3f];

	static uint32 Clz16(uint16 value)
	{
		uint32 n = 0;
		for (int i = 15; i >= 0; i--) { if ((value & (1U << i)) != 0) break; n++; }
		return n;
	}

	static uint32 Clz32(uint32 value)
	{
		uint32 val = (value >> 31) != 0 ? ~value : value;
		uint32 n = 0;
		for (int i = 31; i >= 0; i--) { if ((val & (1U << i)) != 0) break; n++; }
		return n;
	}

	static uint32 U16(int16 x) => (uint32)(uint16)x;
	static uint32 S16(int16 x) => (uint32)(int32)x;

	public uint32 GetDataRegister(uint32 index)
	{
		uint32 data = 0;
		switch (index)
		{
		case 0: data = U16(v.a.x) | (U16(v.a.y) << 16);
		case 1: data = S16(v.a.z);
		case 2: data = U16(v.b.x) | (U16(v.b.y) << 16);
		case 3: data = S16(v.b.z);
		case 4: data = U16(v.c.x) | (U16(v.c.y) << 16);
		case 5: data = S16(v.c.z);
		case 6: data = (uint32)rgbcR | ((uint32)rgbcG << 8) | ((uint32)rgbcB << 16) | ((uint32)rgbcT << 24);
		case 7: data = otz;
		case 8: data = S16(irT);
		case 9: data = S16(ir.x);
		case 10: data = S16(ir.y);
		case 11: data = S16(ir.z);
		case 12: data = U16(screen[0].x) | (U16(screen[0].y) << 16);
		case 13: data = U16(screen[1].x) | (U16(screen[1].y) << 16);
		case 14: data = U16(screen[2].x) | (U16(screen[2].y) << 16);
		case 15: data = U16(screen[2].x) | (U16(screen[2].y) << 16); // not screen[3]
		case 16: data = screen[0].z;
		case 17: data = screen[1].z;
		case 18: data = screen[2].z;
		case 19: data = screen[3].z;
		case 20: data = rgb[0];
		case 21: data = rgb[1];
		case 22: data = rgb[2];
		case 23: data = rgb[3];
		case 24: data = (uint32)macT;
		case 25: data = (uint32)mac.x;
		case 26: data = (uint32)mac.y;
		case 27: data = (uint32)mac.z;
		case 28, 29: // IRGB, ORGB
			{
				uint32 rr = (uint32)Math.Clamp((int32)ir.x / 0x80, 0, 31);
				uint32 gg = (uint32)Math.Clamp((int32)ir.y / 0x80, 0, 31);
				uint32 bb = (uint32)Math.Clamp((int32)ir.z / 0x80, 0, 31);
				data = rr | (gg << 5) | (bb << 10);
			}
		case 30: data = lzcs;
		case 31: data = lzcr;
		default: break;
		}
		return data;
	}

	public void SetDataRegister(uint32 index, uint32 data)
	{
		switch (index)
		{
		case 0: v.a.x = (int16)data; v.a.y = (int16)(data >> 16);
		case 1: v.a.z = (int16)data;
		case 2: v.b.x = (int16)data; v.b.y = (int16)(data >> 16);
		case 3: v.b.z = (int16)data;
		case 4: v.c.x = (int16)data; v.c.y = (int16)(data >> 16);
		case 5: v.c.z = (int16)data;
		case 6: rgbcR = (uint8)data; rgbcG = (uint8)(data >> 8); rgbcB = (uint8)(data >> 16); rgbcT = (uint8)(data >> 24);
		case 7: otz = (uint16)data;
		case 8: irT = (int16)data;
		case 9: ir.x = (int16)data;
		case 10: ir.y = (int16)data;
		case 11: ir.z = (int16)data;
		case 12: screen[0].x = (int16)data; screen[0].y = (int16)(data >> 16);
		case 13: screen[1].x = (int16)data; screen[1].y = (int16)(data >> 16);
		case 14: screen[2].x = (int16)data; screen[2].y = (int16)(data >> 16);
		case 15: // SXP
			screen[0].x = screen[1].x; screen[0].y = screen[1].y;
			screen[1].x = screen[2].x; screen[1].y = screen[2].y;
			screen[2].x = (int16)data; screen[2].y = (int16)(data >> 16);
		case 16: screen[0].z = (uint16)data;
		case 17: screen[1].z = (uint16)data;
		case 18: screen[2].z = (uint16)data;
		case 19: screen[3].z = (uint16)data;
		case 20: rgb[0] = data;
		case 21: rgb[1] = data;
		case 22: rgb[2] = data;
		case 23: rgb[3] = data;
		case 24: macT = (int32)data;
		case 25: mac.x = (int32)data;
		case 26: mac.y = (int32)data;
		case 27: mac.z = (int32)data;
		case 28:
			ir.x = (int16)((data & 31) * 0x80);
			ir.y = (int16)(((data >> 5) & 31) * 0x80);
			ir.z = (int16)(((data >> 10) & 31) * 0x80);
		case 29: break;
		case 30:
			lzcs = data;
			lzcr = Clz32(lzcs);
		case 31: break;
		default: break;
		}
	}

	public uint32 GetControlRegister(uint32 index)
	{
		uint32 data = 0;
		switch (index)
		{
		case 0: data = U16(rotation.a.x) | (U16(rotation.a.y) << 16);
		case 1: data = U16(rotation.a.z) | (U16(rotation.b.x) << 16);
		case 2: data = U16(rotation.b.y) | (U16(rotation.b.z) << 16);
		case 3: data = U16(rotation.c.x) | (U16(rotation.c.y) << 16);
		case 4: data = S16(rotation.c.z);
		case 5: data = (uint32)translation.x;
		case 6: data = (uint32)translation.y;
		case 7: data = (uint32)translation.z;
		case 8: data = U16(light.a.x) | (U16(light.a.y) << 16);
		case 9: data = U16(light.a.z) | (U16(light.b.x) << 16);
		case 10: data = U16(light.b.y) | (U16(light.b.z) << 16);
		case 11: data = U16(light.c.x) | (U16(light.c.y) << 16);
		case 12: data = S16(light.c.z);
		case 13: data = (uint32)backgroundColor.x;
		case 14: data = (uint32)backgroundColor.y;
		case 15: data = (uint32)backgroundColor.z;
		case 16: data = U16(color.a.x) | (U16(color.a.y) << 16);
		case 17: data = U16(color.a.z) | (U16(color.b.x) << 16);
		case 18: data = U16(color.b.y) | (U16(color.b.z) << 16);
		case 19: data = U16(color.c.x) | (U16(color.c.y) << 16);
		case 20: data = S16(color.c.z);
		case 21: data = (uint32)farColor.x;
		case 22: data = (uint32)farColor.y;
		case 23: data = (uint32)farColor.z;
		case 24: data = (uint32)ofx;
		case 25: data = (uint32)ofy;
		case 26: data = (uint32)(int32)(int16)h;
		case 27: data = (uint32)(int32)dqa;
		case 28: data = (uint32)dqb;
		case 29: data = (uint32)(int32)zsf3;
		case 30: data = (uint32)(int32)zsf4;
		case 31: data = flag;
		default: break;
		}
		return data;
	}

	public void SetControlRegister(uint32 index, uint32 data)
	{
		switch (index)
		{
		case 0: rotation.a.x = (int16)data; rotation.a.y = (int16)(data >> 16);
		case 1: rotation.a.z = (int16)data; rotation.b.x = (int16)(data >> 16);
		case 2: rotation.b.y = (int16)data; rotation.b.z = (int16)(data >> 16);
		case 3: rotation.c.x = (int16)data; rotation.c.y = (int16)(data >> 16);
		case 4: rotation.c.z = (int16)data;
		case 5: translation.x = (int32)data;
		case 6: translation.y = (int32)data;
		case 7: translation.z = (int32)data;
		case 8: light.a.x = (int16)data; light.a.y = (int16)(data >> 16);
		case 9: light.a.z = (int16)data; light.b.x = (int16)(data >> 16);
		case 10: light.b.y = (int16)data; light.b.z = (int16)(data >> 16);
		case 11: light.c.x = (int16)data; light.c.y = (int16)(data >> 16);
		case 12: light.c.z = (int16)data;
		case 13: backgroundColor.x = (int32)data;
		case 14: backgroundColor.y = (int32)data;
		case 15: backgroundColor.z = (int32)data;
		case 16: color.a.x = (int16)data; color.a.y = (int16)(data >> 16);
		case 17: color.a.z = (int16)data; color.b.x = (int16)(data >> 16);
		case 18: color.b.y = (int16)data; color.b.z = (int16)(data >> 16);
		case 19: color.c.x = (int16)data; color.c.y = (int16)(data >> 16);
		case 20: color.c.z = (int16)data;
		case 21: farColor.x = (int32)data;
		case 22: farColor.y = (int32)data;
		case 23: farColor.z = (int32)data;
		case 24: ofx = (int32)data;
		case 25: ofy = (int32)data;
		case 26: h = (uint16)data;
		case 27: dqa = (int16)data;
		case 28: dqb = (int32)data;
		case 29: zsf3 = (int16)data;
		case 30: zsf4 = (int16)data;
		case 31: flag = data & 0x7ffff000; Epilogue();
		default: break;
		}
	}

	// ---- helpers ----
	int64 CheckMac(int id, int64 value)
	{
		int64 min = -(1L << (id == 0 ? 31 : 43));
		int64 max = (1L << (id == 0 ? 31 : 43)) - 1;
		if (value < min)
		{
			if (id == 0) SetFlag(Mac0Under);
			if (id == 1) SetFlag(Mac1Under);
			if (id == 2) SetFlag(Mac2Under);
			if (id == 3) SetFlag(Mac3Under);
		}
		if (value > max)
		{
			if (id == 0) SetFlag(Mac0Over);
			if (id == 1) SetFlag(Mac1Over);
			if (id == 2) SetFlag(Mac2Over);
			if (id == 3) SetFlag(Mac3Over);
		}
		return value;
	}

	int64 Extend(int id, int64 macValue)
	{
		CheckMac(id, macValue);
		return (macValue << 20) >> 20; // sclip<44>
	}

	int32 SaturateIr(int id, int32 valueIn, bool lmFlag = false)
	{
		var value = valueIn;
		int32 min = id == 0 ? 0x0000 : -0x8000;
		int32 max = id == 0 ? 0x1000 : 0x7fff;
		int32 lmm = lmFlag ? 0 : min;
		if (value < lmm)
		{
			value = lmm;
			if (id == 0) SetFlag(Ir0Sat);
			if (id == 1) SetFlag(Ir1Sat);
			if (id == 2) SetFlag(Ir2Sat);
			if (id == 3) SetFlag(Ir3Sat);
		}
		if (value > max)
		{
			value = max;
			if (id == 0) SetFlag(Ir0Sat);
			if (id == 1) SetFlag(Ir1Sat);
			if (id == 2) SetFlag(Ir2Sat);
			if (id == 3) SetFlag(Ir3Sat);
		}
		return value;
	}

	uint8 SaturateColor(int id, int32 value)
	{
		if (value < 0 || value > 255)
		{
			if (id == 0) SetFlag(RSat);
			if (id == 1) SetFlag(GSat);
			if (id == 2) SetFlag(BSat);
			return (uint8)(value < 0 ? 0 : 255);
		}
		return (uint8)value;
	}

	int64 SetMac(int id, int64 value)
	{
		CheckMac(id, value);
		if (id == 0) { macT = (int32)value; return value; }
		if (id == 1) { mac.x = (int32)(value >> sf); return value >> sf; }
		if (id == 2) { mac.y = (int32)(value >> sf); return value >> sf; }
		mac.z = (int32)(value >> sf);
		return value >> sf;
	}

	void SetIr(int id, int32 value, bool lmFlag = false)
	{
		if (id == 0) irT = (int16)SaturateIr(0, value, lmFlag);
		if (id == 1) ir.x = (int16)SaturateIr(1, value, lmFlag);
		if (id == 2) ir.y = (int16)SaturateIr(2, value, lmFlag);
		if (id == 3) ir.z = (int16)SaturateIr(3, value, lmFlag);
	}

	void SetMacAndIr(int id, int64 value, bool lmFlag = false)
	{
		SetIr(id, (int32)SetMac(id, value), lmFlag);
	}

	void SetMacAndIrV(V64 vector)
	{
		SetMacAndIr(1, vector.x, lm);
		SetMacAndIr(2, vector.y, lm);
		SetMacAndIr(3, vector.z, lm);
	}

	void SetOtz(int64 valueIn)
	{
		int64 value = valueIn >> 12;
		if (value < 0) { otz = 0; SetFlag(OtzSat); return; }
		if (value > 0xffff) { otz = 0xffff; SetFlag(OtzSat); return; }
		otz = (uint16)value;
	}

	V64 MatrixMultiply(M16 matrix, V16 vector, V32 trans = default)
	{
		int64 x = Extend(1, Extend(1, Extend(1, ((int64)trans.x << 12) + (int64)matrix.a.x * vector.x) + (int64)matrix.a.y * vector.y) + (int64)matrix.a.z * vector.z);
		int64 y = Extend(2, Extend(2, Extend(2, ((int64)trans.y << 12) + (int64)matrix.b.x * vector.x) + (int64)matrix.b.y * vector.y) + (int64)matrix.b.z * vector.z);
		int64 z = Extend(3, Extend(3, Extend(3, ((int64)trans.z << 12) + (int64)matrix.c.x * vector.x) + (int64)matrix.c.y * vector.y) + (int64)matrix.c.z * vector.z);
		return .() { x = x, y = y, z = z };
	}

	V64 VectorMultiply(V16 vector1, V16 vector2, V16 trans = default)
	{
		int64 x = ((int64)trans.x << 12) + (int64)vector1.x * vector2.x;
		int64 y = ((int64)trans.y << 12) + (int64)vector1.y * vector2.y;
		int64 z = ((int64)trans.z << 12) + (int64)vector1.z * vector2.z;
		return .() { x = x, y = y, z = z };
	}

	V64 VectorMultiplyScalar(V16 vector, int16 scalar)
	{
		return .() { x = (int64)vector.x * scalar, y = (int64)vector.y * scalar, z = (int64)vector.z * scalar };
	}

	uint32 Divide(uint32 lhsIn, uint32 rhsIn)
	{
		var lhs = lhsIn;
		var rhs = rhsIn;
		if (rhs * 2 <= lhs)
		{
			SetFlag(DivOver);
			return 0x1ffff;
		}

		uint32 shift = Clz16((uint16)rhs);
		lhs <<= (int)shift;
		rhs <<= (int)shift;

		uint32 divisor = rhs | 0x8000;
		int32 x = (int32)(0x101 + mTable[(int)(((divisor & 0x7fff) + 0x40) >> 7)]);
		int32 d = ((int32)divisor * -x + 0x80) >> 8;
		uint32 reciprocal = (uint32)((x * (0x20000 + d) + 0x80) >> 8);
		uint32 result = (uint32)(((uint64)lhs * reciprocal + 0x8000) >> 16);
		return result < 0x1ffffU ? result : 0x1ffffU;
	}

	void PushScreenX(int32 sxIn)
	{
		var sx = sxIn;
		if (sx < -1024) { sx = -1024; SetFlag(Sx2Sat); }
		if (sx > 1023) { sx = 1023; SetFlag(Sx2Sat); }
		screen[0].x = screen[1].x;
		screen[1].x = screen[2].x;
		screen[2].x = (int16)sx;
	}

	void PushScreenY(int32 syIn)
	{
		var sy = syIn;
		if (sy < -1024) { sy = -1024; SetFlag(Sy2Sat); }
		if (sy > 1023) { sy = 1023; SetFlag(Sy2Sat); }
		screen[0].y = screen[1].y;
		screen[1].y = screen[2].y;
		screen[2].y = (int16)sy;
	}

	void PushScreenZ(int32 szIn)
	{
		var sz = szIn;
		if (sz < 0) { sz = 0; SetFlag(Sz3Sat); }
		if (sz > 0xffff) { sz = 0xffff; SetFlag(Sz3Sat); }
		screen[0].z = screen[1].z;
		screen[1].z = screen[2].z;
		screen[2].z = screen[3].z;
		screen[3].z = (uint16)sz;
	}

	void PushColorRgb(int32 rIn, int32 gIn, int32 bIn)
	{
		uint32 rr = SaturateColor(0, rIn);
		uint32 gg = SaturateColor(1, gIn);
		uint32 bb = SaturateColor(2, bIn);
		rgb[0] = rgb[1];
		rgb[1] = rgb[2];
		rgb[2] = rr | (gg << 8) | (bb << 16) | ((uint32)rgbcT << 24);
	}

	void PushColor() { PushColorRgb(mac.x >> 4, mac.y >> 4, mac.z >> 4); }

	void Prologue() { flag = 0; }
	void PrologueLmSf(bool lmFlag, int sfValue) { lm = lmFlag; sf = sfValue; flag = 0; }
	void Epilogue() { if ((flag & 0x7f87e000) != 0) flag |= 0x80000000; else flag &= 0x7fffffff; }

	V16 IrVec() => .() { x = ir.x, y = ir.y, z = ir.z };
	V16 RgbcVec() => .() { x = (int16)((int32)rgbcR << 4), y = (int16)((int32)rgbcG << 4), z = (int16)((int32)rgbcB << 4) };

	// ---- instructions ----
	public void AVSZ3()
	{
		Prologue();
		SetOtz(SetMac(0, (int64)zsf3 * ((int32)screen[1].z + screen[2].z + screen[3].z)));
		Epilogue();
	}

	public void AVSZ4()
	{
		Prologue();
		SetOtz(SetMac(0, (int64)zsf4 * ((int32)screen[0].z + screen[1].z + screen[2].z + screen[3].z)));
		Epilogue();
	}

	public void CC(bool lmFlag, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		SetMacAndIrV(MatrixMultiply(color, IrVec(), backgroundColor));
		SetMacAndIrV(VectorMultiply(RgbcVec(), IrVec()));
		PushColor();
		Epilogue();
	}

	public void CDP(bool lmFlag, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		SetMacAndIrV(MatrixMultiply(color, IrVec(), backgroundColor));

		V16 i = IrVec();
		SetMacAndIr(1, ((int64)farColor.x << 12) - (int64)(((int32)rgbcR << 4) * ir.x));
		SetMacAndIr(2, ((int64)farColor.y << 12) - (int64)(((int32)rgbcG << 4) * ir.y));
		SetMacAndIr(3, ((int64)farColor.z << 12) - (int64)(((int32)rgbcB << 4) * ir.z));

		SetMacAndIr(1, (int64)(((int32)rgbcR << 4) * i.x) + (int64)irT * ir.x, lmFlag);
		SetMacAndIr(2, (int64)(((int32)rgbcG << 4) * i.y) + (int64)irT * ir.y, lmFlag);
		SetMacAndIr(3, (int64)(((int32)rgbcB << 4) * i.z) + (int64)irT * ir.z, lmFlag);
		PushColor();
		Epilogue();
	}

	public void DCPL(bool lmFlag, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		V16 i = IrVec();
		V16 col = RgbcVec();
		SetMacAndIr(1, ((int64)farColor.x << 12) - (int64)col.x * i.x);
		SetMacAndIr(2, ((int64)farColor.y << 12) - (int64)col.y * i.y);
		SetMacAndIr(3, ((int64)farColor.z << 12) - (int64)col.z * i.z);

		SetMacAndIr(1, (int64)col.x * i.x + (int64)irT * ir.x, lmFlag);
		SetMacAndIr(2, (int64)col.y * i.y + (int64)irT * ir.y, lmFlag);
		SetMacAndIr(3, (int64)col.z * i.z + (int64)irT * ir.z, lmFlag);
		PushColor();
		Epilogue();
	}

	// meta-instruction
	void DPC(V16 col)
	{
		SetMacAndIr(1, ((int64)farColor.x << 12) - ((int64)col.x << 12));
		SetMacAndIr(2, ((int64)farColor.y << 12) - ((int64)col.y << 12));
		SetMacAndIr(3, ((int64)farColor.z << 12) - ((int64)col.z << 12));

		SetMacAndIrV(VectorMultiply(.() { x = irT, y = irT, z = irT }, IrVec(), col));
		PushColor();
	}

	public void DPCS(bool lmFlag, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		DPC(RgbcVec());
		Epilogue();
	}

	public void DPCT(bool lmFlag, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		// each DPC pushes the colour FIFO (rgb[0] = rgb[1] ...), so RGB0 must be re-read for every pass (RGB0, RGB1, RGB2)
		DPC(Rgb0Vec());
		DPC(Rgb0Vec());
		DPC(Rgb0Vec());
		Epilogue();
	}

	V16 Rgb0Vec() => .() { x = (int16)((int32)(uint8)(rgb[0] >> 0) << 4), y = (int16)((int32)(uint8)(rgb[0] >> 8) << 4), z = (int16)((int32)(uint8)(rgb[0] >> 16) << 4) };

	public void GPF(bool lmFlag, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		SetMacAndIrV(VectorMultiplyScalar(IrVec(), irT));
		PushColor();
		Epilogue();
	}

	public void GPL(bool lmFlag, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		SetMacAndIr(1, ((int64)mac.x << sf) + (int64)irT * ir.x, lmFlag);
		SetMacAndIr(2, ((int64)mac.y << sf) + (int64)irT * ir.y, lmFlag);
		SetMacAndIr(3, ((int64)mac.z << sf) + (int64)irT * ir.z, lmFlag);
		PushColor();
		Epilogue();
	}

	public void INTPL(bool lmFlag, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		V16 i = IrVec();
		SetMacAndIr(1, ((int64)farColor.x << 12) - ((int64)i.x << 12));
		SetMacAndIr(2, ((int64)farColor.y << 12) - ((int64)i.y << 12));
		SetMacAndIr(3, ((int64)farColor.z << 12) - ((int64)i.z << 12));

		SetMacAndIr(1, (int64)irT * ir.x + ((int64)i.x << 12), lmFlag);
		SetMacAndIr(2, (int64)irT * ir.y + ((int64)i.y << 12), lmFlag);
		SetMacAndIr(3, (int64)irT * ir.z + ((int64)i.z << 12), lmFlag);

		PushColor();
		Epilogue();
	}

	public void MVMVA(bool lmFlag, uint32 tv, uint32 mv, uint32 mm, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		V32 tr = default;
		switch (tv)
		{
		case 0: tr = translation;
		case 1: tr = backgroundColor;
		case 2: tr = farColor;
		default: tr = default;
		}

		V16 vector = default;
		switch (mv)
		{
		case 0: vector = v.a;
		case 1: vector = v.b;
		case 2: vector = v.c;
		default: vector = IrVec();
		}

		M16 matrix = default;
		switch (mm)
		{
		case 0: matrix = rotation;
		case 1: matrix = light;
		case 2: matrix = color;
		default: // reserved
			matrix.a.x = (int16)(-((int32)rgbcR << 4)); matrix.a.y = (int16)((int32)rgbcR << 4); matrix.a.z = irT;
			matrix.b.x = rotation.a.z; matrix.b.y = rotation.a.z; matrix.b.z = rotation.a.z;
			matrix.c.x = rotation.b.y; matrix.c.y = rotation.b.y; matrix.c.z = rotation.b.y;
		}

		if (tv != 2)
		{
			SetMacAndIrV(MatrixMultiply(matrix, vector, tr));
		}
		else
		{
			SetIr(1, (int32)(Extend(1, ((int64)tr.x << 12) + (int64)matrix.a.x * vector.x) >> sf));
			SetIr(2, (int32)(Extend(2, ((int64)tr.y << 12) + (int64)matrix.b.x * vector.x) >> sf));
			SetIr(3, (int32)(Extend(3, ((int64)tr.z << 12) + (int64)matrix.c.x * vector.x) >> sf));

			V64 result = default;
			result.x = Extend(1, Extend(1, (int64)matrix.a.y * vector.y) + (int64)matrix.a.z * vector.z);
			result.y = Extend(2, Extend(2, (int64)matrix.b.y * vector.y) + (int64)matrix.b.z * vector.z);
			result.z = Extend(3, Extend(3, (int64)matrix.c.y * vector.y) + (int64)matrix.c.z * vector.z);
			SetMacAndIrV(result);
		}
		Epilogue();
	}

	// meta-instruction
	void NC(int m, V16 vector)
	{
		SetMacAndIrV(MatrixMultiply(light, vector));
		SetMacAndIrV(MatrixMultiply(color, IrVec(), backgroundColor));

		if (m == 1)
		{
			SetMacAndIr(1, (int64)(((int32)rgbcR << 4) * ir.x));
			SetMacAndIr(2, (int64)(((int32)rgbcG << 4) * ir.y));
			SetMacAndIr(3, (int64)(((int32)rgbcB << 4) * ir.z));
		}

		if (m == 2)
		{
			V16 i = IrVec();
			SetMacAndIr(1, ((int64)farColor.x << 12) - (int64)(((int32)rgbcR << 4) * i.x));
			SetMacAndIr(2, ((int64)farColor.y << 12) - (int64)(((int32)rgbcG << 4) * i.y));
			SetMacAndIr(3, ((int64)farColor.z << 12) - (int64)(((int32)rgbcB << 4) * i.z));

			SetMacAndIr(1, (int64)(((int32)rgbcR << 4) * i.x) + (int64)irT * ir.x, lm);
			SetMacAndIr(2, (int64)(((int32)rgbcG << 4) * i.y) + (int64)irT * ir.y, lm);
			SetMacAndIr(3, (int64)(((int32)rgbcB << 4) * i.z) + (int64)irT * ir.z, lm);
		}

		PushColor();
	}

	public void NCCS(bool lmFlag, int sfValue) { PrologueLmSf(lmFlag, sfValue); NC(1, v.a); Epilogue(); }
	public void NCCT(bool lmFlag, int sfValue) { PrologueLmSf(lmFlag, sfValue); NC(1, v.a); NC(1, v.b); NC(1, v.c); Epilogue(); }
	public void NCDS(bool lmFlag, int sfValue) { PrologueLmSf(lmFlag, sfValue); NC(2, v.a); Epilogue(); }
	public void NCDT(bool lmFlag, int sfValue) { PrologueLmSf(lmFlag, sfValue); NC(2, v.a); NC(2, v.b); NC(2, v.c); Epilogue(); }
	public void NCS(bool lmFlag, int sfValue) { PrologueLmSf(lmFlag, sfValue); NC(0, v.a); Epilogue(); }
	public void NCT(bool lmFlag, int sfValue) { PrologueLmSf(lmFlag, sfValue); NC(0, v.a); NC(0, v.b); NC(0, v.c); Epilogue(); }

	public void NCLIP()
	{
		Prologue();
		int64 p0 = (int64)screen[0].x * (int64)screen[1].y;
		int64 p1 = (int64)screen[1].x * (int64)screen[2].y;
		int64 p2 = (int64)screen[2].x * (int64)screen[0].y;
		int64 p3 = (int64)screen[0].x * (int64)screen[2].y;
		int64 p4 = (int64)screen[1].x * (int64)screen[0].y;
		int64 p5 = (int64)screen[2].x * (int64)screen[1].y;
		SetMac(0, p0 + p1 + p2 - p3 - p4 - p5);
		Epilogue();
	}

	public void OP(bool lmFlag, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		SetMac(1, (int64)((int32)rotation.b.y * ir.z - (int32)rotation.c.z * ir.y));
		SetMac(2, (int64)((int32)rotation.c.z * ir.x - (int32)rotation.a.x * ir.z));
		SetMac(3, (int64)((int32)rotation.a.x * ir.y - (int32)rotation.b.y * ir.x));

		SetIr(1, mac.x, lmFlag);
		SetIr(2, mac.y, lmFlag);
		SetIr(3, mac.z, lmFlag);
		Epilogue();
	}

	// meta-instruction: rotation, translation, and perspective transformation
	void RTP(V16 vector, bool last)
	{
		let result = MatrixMultiply(rotation, vector, translation);
		int64 x = result.x; int64 y = result.y; int64 z = result.z;
		SetMacAndIr(1, x, lm);
		SetMacAndIr(2, y, lm);
		SetMac(3, z);
		SaturateIr(3, (int32)(z >> 12));
		ir.z = (int16)Math.Clamp(mac.z, lm ? 0 : -0x8000, 0x7fff);

		PushScreenZ((int32)(z >> 12));
		int64 dv = Divide(h, screen[3].z);
		int32 sx = (int32)(CheckMac(0, (int64)((float)(dv * ir.x)) + ofx) >> 16);
		int32 sy = (int32)(CheckMac(0, dv * ir.y + ofy) >> 16);
		PushScreenX(sx);
		PushScreenY(sy);
		if (!last) return;

		int64 sz = SetMac(0, dv * dqa + dqb);
		irT = (int16)SaturateIr(0, (int32)(sz >> 12));
	}

	public void RTPS(bool lmFlag, int sfValue) { PrologueLmSf(lmFlag, sfValue); RTP(v.a, true); Epilogue(); }
	public void RTPT(bool lmFlag, int sfValue) { PrologueLmSf(lmFlag, sfValue); RTP(v.a, false); RTP(v.b, false); RTP(v.c, true); Epilogue(); }

	public void SQR(bool lmFlag, int sfValue)
	{
		PrologueLmSf(lmFlag, sfValue);
		SetMacAndIrV(VectorMultiply(IrVec(), IrVec()));
		Epilogue();
	}
}
