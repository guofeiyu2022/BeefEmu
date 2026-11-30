// Ported from ares (ISC license), ares/n64/rsp/interpreter-vpu.cpp (Accuracy::RSP::SISD reference path) and the COP2/LWC2/SWC2
// dispatch of interpreter.cpp. Vector registers are 8 x uint16 lanes; lane n is ares' r128::element(n) / u16(n) (lane 0 holds
// the most significant bytes), byte(2n) is the high byte of lane n and byte(2n+1) its low byte.
// Differences from ares' SISD code: VCL computes the carry from the real 17-bit sum (the SISD source compares the sum with
// itself, which is always "no carry"; this matches the SSE4.1 path ares uses on real hardware).
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
using System;

namespace BeefEmu.N64;

extension Rsp
{
	// vector state (RSP::VU)
	public uint16[256] mVr;                      // vpu.r[32], 8 lanes each
	public uint16[8] mAccH, mAccM, mAccL;        // vpu.acch / accm / accl
	public uint16[8] mVcoH, mVcoL, mVccH, mVccL; // 0 or 0xffff per lane
	public uint16[8] mVce;
	public int16 mDivIn, mDivOut;
	public bool mDivDp;
	uint16* mV;

	// unserialized tables (RSP::reciprocals / inverseSquareRoots) and the broadcast selector (r128::operator())
	public static uint16[512] sReciprocals;
	public static uint16[512] sInvSqrt;
	static uint8[128] sBcast;
	static bool sTablesDone;

	static void InitTables()
	{
		if (sTablesDone) return;
		sTablesDone = true;

		sReciprocals[0] = 0xffff;
		for (uint64 index = 1; index < 512; index++)
		{
			uint64 a = index + 512;
			uint64 b = (1UL << 34) / a;
			sReciprocals[index] = (uint16)((b + 1) >> 8);
		}

		for (uint64 index = 0; index < 512; index++)
		{
			uint64 a = (index + 512) >> (int)(index & 1);
			uint64 b = 1UL << 17;
			// find the largest b where b < 1.0 / sqrt(a)
			while (a * (b + 1) * (b + 1) < (1UL << 44)) b++;
			sInvSqrt[index] = (uint16)(b >> 1);
		}

		// element selectors: 0/1 whole vector, 2..3 scalar quarter, 4..7 scalar half, 8..15 scalar whole
		for (int n < 8)
		{
			sBcast[0 * 8 + n] = (uint8)n;
			sBcast[1 * 8 + n] = (uint8)n;
			sBcast[2 * 8 + n] = (uint8)(n & ~1);
			sBcast[3 * 8 + n] = (uint8)(n | 1);
			for (int h < 4) sBcast[(4 + h) * 8 + n] = (uint8)((n & 4) | h);
			for (int w < 8) sBcast[(8 + w) * 8 + n] = (uint8)w;
		}
	}

	void PowerVpu()
	{
		mV = &mVr[0];
		for (int i < 256) mVr[i] = 0;
		for (int i < 8)
		{
			mAccH[i] = mAccM[i] = mAccL[i] = 0;
			mVcoH[i] = mVcoL[i] = mVccH[i] = mVccL[i] = 0;
			mVce[i] = 0;
		}
		mDivIn = 0;
		mDivOut = 0;
		mDivDp = false;
	}

	// ---- helpers ----
	[DisableChecks, Inline] static uint32 GetB(uint16* p, uint32 i)
	{
		uint32 w = p[i >> 1];
		return (i & 1) == 0 ? w >> 8 : w & 0xff;
	}

	[DisableChecks, Inline] static void SetB(uint16* p, uint32 i, uint32 v)
	{
		let k = i >> 1;
		if ((i & 1) == 0) p[k] = (uint16)((p[k] & 0x00ff) | ((v & 0xff) << 8));
		else p[k] = (uint16)((p[k] & 0xff00) | (v & 0xff));
	}

	[DisableChecks, Inline] static uint16 Clamp16(int32 v) => (uint16)(v > 32767 ? 32767 : (v < -32768 ? -32768 : v));
	[DisableChecks, Inline] static uint16 Clamp16(int64 v) => (uint16)(v > 32767 ? 32767 : (v < -32768 ? -32768 : (int32)v));
	[DisableChecks, Inline] static uint16 Flag(bool b) => b ? (uint16)0xffff : (uint16)0;

	[DisableChecks, Inline] uint64 AccGet(int n) => (uint64)mAccH[n] << 32 | (uint64)mAccM[n] << 16 | (uint64)mAccL[n];
	[DisableChecks, Inline] void AccSet(int n, uint64 v)
	{
		mAccH[n] = (uint16)(v >> 32);
		mAccM[n] = (uint16)(v >> 16);
		mAccL[n] = (uint16)v;
	}

	// RSP::accumulatorSaturate
	[DisableChecks, Inline] uint16 AccSat(int n, bool slice, uint16 negative, uint16 positive)
	{
		if ((int16)mAccH[n] < 0)
		{
			if (mAccH[n] != 0xffff) return negative;
			if ((int16)mAccM[n] >= 0) return negative;
		}
		else
		{
			if (mAccH[n] != 0x0000) return positive;
			if ((int16)mAccM[n] < 0) return positive;
		}
		return !slice ? mAccL[n] : mAccM[n];
	}

	[DisableChecks, Inline] static uint32 CountLeadingZeros(uint32 valueIn)
	{
		var value = valueIn;
		uint32 n = 0;
		if ((value & 0xffff0000) == 0) { n += 16; value <<= 16; }
		if ((value & 0xff000000) == 0) { n += 8; value <<= 8; }
		if ((value & 0xf0000000) == 0) { n += 4; value <<= 4; }
		if ((value & 0xc0000000) == 0) { n += 2; value <<= 2; }
		if ((value & 0x80000000) == 0) { n += 1; }
		return n;
	}

	// RSP::interpreterVU: COP2 moves (rs field < 0x10) and vector operations (rs field >= 0x10)
	[DisableChecks] void ExecVu(uint32 op)
	{
		let sub = (op >> 21) & 0x1f;
		if (sub < 0x10)
		{
			let rtn = (op >> 16) & 31;
			let rdn = (op >> 11) & 31;
			let e = (op >> 7) & 15;
			switch (sub)
			{
			case 0x00: // MFC2
				if (rtn != 0)
				{
					uint16* vs = mV + rdn * 8;
					uint32 hi = GetB(vs, e & 15);
					uint32 lo = GetB(vs, (e + 1) & 15);
					mR[rtn] = (uint32)(int32)(int16)(hi << 8 | lo);
				}
			case 0x02: // CFC2
				if (rtn != 0)
				{
					uint16* hi = null;
					uint16* lo = null;
					uint16[8] zero = default;
					switch (rdn & 3)
					{
					case 0: hi = &mVcoH[0]; lo = &mVcoL[0];
					case 1: hi = &mVccH[0]; lo = &mVccL[0];
					default: hi = &zero[0]; lo = &mVce[0]; // 2 and 3 (3 unverified)
					}
					uint32 v = 0;
					for (int n < 8)
					{
						if (lo[n] != 0) v |= 1U << n;
						if (hi[n] != 0) v |= 1U << (8 + n);
					}
					mR[rtn] = (uint32)(int32)(int16)v;
				}
			case 0x04: // MTC2
				{
					uint16* vs = mV + rdn * 8;
					uint32 t = mR[rtn];
					SetB(vs, e, t >> 8);
					if (e != 15) SetB(vs, e + 1, t);
				}
			case 0x06: // CTC2
				{
					uint16* hi = null;
					uint16* lo = null;
					uint16[8] dummy = default;
					switch (rdn & 3)
					{
					case 0: hi = &mVcoH[0]; lo = &mVcoL[0];
					case 1: hi = &mVccH[0]; lo = &mVccL[0];
					default: hi = &dummy[0]; lo = &mVce[0];
					}
					uint32 t = mR[rtn];
					for (int n < 8)
					{
						lo[n] = Flag((t & (1U << n)) != 0);
						hi[n] = Flag((t & (1U << (8 + n))) != 0);
					}
				}
			default: Invalid();
			}
			return;
		}

		VectorOp(op);
	}

	// ---- vector computational instructions ----
	[DisableChecks] void VectorOp(uint32 op)
	{
		let func = op & 0x3f;
		let e = (int)((op >> 21) & 15);
		let vdn = (op >> 6) & 31;
		let vsn = (op >> 11) & 31;
		let vtn = (op >> 16) & 31;
		let de = (int)((op >> 11) & 7);

		uint16* vd = mV + vdn * 8;
		uint16* vs = mV + vsn * 8;
		uint16* vt = mV + vtn * 8;
		uint16* accH = &mAccH[0];
		uint16* accM = &mAccM[0];
		uint16* accL = &mAccL[0];
		uint16* vcoH = &mVcoH[0];
		uint16* vcoL = &mVcoL[0];
		uint16* vccH = &mVccH[0];
		uint16* vccL = &mVccL[0];
		uint16* vce = &mVce[0];

		// vte = vt(e): a copy for the broadcast forms (vd may alias vt); e = 0/1 is the identity and every lane only
		// reads its own lane of vt before writing its own lane of vd, so vt can be used directly
		uint16[8] vteBuf = ?;
		uint16* vte = vt;
		if (e >= 2)
		{
			uint8* sel = &sBcast[e * 8];
			for (int n < 8) vteBuf[n] = vt[sel[n]];
			vte = &vteBuf[0];
		}

		switch (func)
		{
		case 0x00, 0x01: // VMULF VMULU
			{
				bool u = func == 1;
				for (int n < 8)
				{
					AccSet(n, (uint64)((int64)(int16)vs[n] * (int64)(int16)vte[n] * 2 + 0x8000));
					if (!u) vd[n] = AccSat(n, true, 0x8000, 0x7fff);
					else
					{
						int16 h = (int16)accH[n];
						int16 m = (int16)accM[n];
						vd[n] = h < 0 ? 0 : ((h ^ m) < 0 ? 0xffff : accM[n]);
					}
				}
			}
		case 0x02, 0x0a: // VRNDP VRNDN
			{
				bool d = func == 0x02;
				for (int n < 8)
				{
					int64 product = (int64)(int16)vte[n];
					if ((vsn & 1) != 0) product <<= 16;
					int64 acc = (int64)(((uint64)accH[n] << 48) | ((uint64)accM[n] << 32) | ((uint64)accL[n] << 16)) >> 16;
					if (!d && acc < 0) acc = ((acc + product) << 16) >> 16;
					if (d && acc >= 0) acc = ((acc + product) << 16) >> 16;
					accH[n] = (uint16)(acc >> 32);
					accM[n] = (uint16)(acc >> 16);
					accL[n] = (uint16)acc;
					vd[n] = Clamp16(acc >> 16);
				}
			}
		case 0x03: // VMULQ
			for (int n < 8)
			{
				int32 product = (int32)(int16)vs[n] * (int32)(int16)vte[n];
				if (product < 0) product += 31; // round
				accH[n] = (uint16)(product >> 16);
				accM[n] = (uint16)product;
				accL[n] = 0;
				vd[n] = (uint16)(Clamp16(product >> 1) & ~15);
			}
		case 0x04: // VMUDL
			{
				for (int n < 8)
				{
					uint32 p = (uint32)vs[n] * (uint32)vte[n];
					AccSet(n, (uint64)(uint16)(p >> 16));
				}
				for (int n < 8) vd[n] = accL[n];
			}
		case 0x05: // VMUDM
			{
				for (int n < 8)
					AccSet(n, (uint64)(int64)((int32)(int16)vs[n] * (int32)vte[n]));
				for (int n < 8) vd[n] = accM[n];
			}
		case 0x06: // VMUDN
			{
				for (int n < 8)
					AccSet(n, (uint64)(int64)((int32)vs[n] * (int32)(int16)vte[n]));
				for (int n < 8) vd[n] = accL[n];
			}
		case 0x07: // VMUDH
			for (int n < 8)
			{
				AccSet(n, (uint64)((int64)((int32)(int16)vs[n] * (int32)(int16)vte[n]) << 16));
				vd[n] = AccSat(n, true, 0x8000, 0x7fff);
			}
		case 0x08, 0x09: // VMACF VMACU
			{
				bool u = func == 9;
				for (int n < 8)
				{
					AccSet(n, AccGet(n) + (uint64)((int64)(int16)vs[n] * (int64)(int16)vte[n] * 2));
					if (!u) vd[n] = AccSat(n, true, 0x8000, 0x7fff);
					else
					{
						int16 h = (int16)accH[n];
						vd[n] = h < 0 ? 0 : ((h != 0 || (int16)accM[n] < 0) ? 0xffff : accM[n]);
					}
				}
			}
		case 0x0b: // VMACQ
			for (int n < 8)
			{
				int32 product = (int32)(((uint32)accH[n] << 16) | accM[n]);
				if (product < 0 && (product & (1 << 5)) == 0) product += 32;
				else if (product >= 32 && (product & (1 << 5)) == 0) product -= 32;
				accH[n] = (uint16)(product >> 16);
				accM[n] = (uint16)product;
				vd[n] = (uint16)(Clamp16(product >> 1) & ~15);
			}
		case 0x0c: // VMADL
			for (int n < 8)
			{
				uint32 p = ((uint32)vs[n] * (uint32)vte[n]) >> 16;
				AccSet(n, AccGet(n) + (uint64)p);
				vd[n] = AccSat(n, false, 0x0000, 0xffff);
			}
		case 0x0d: // VMADM
			for (int n < 8)
			{
				AccSet(n, AccGet(n) + (uint64)(int64)((int32)(int16)vs[n] * (int32)vte[n]));
				vd[n] = AccSat(n, true, 0x8000, 0x7fff);
			}
		case 0x0e: // VMADN
			for (int n < 8)
			{
				AccSet(n, AccGet(n) + (uint64)(int64)((int32)vs[n] * (int32)(int16)vte[n]));
				vd[n] = AccSat(n, false, 0x0000, 0xffff);
			}
		case 0x0f: // VMADH
			for (int n < 8)
			{
				uint32 result = (uint32)(AccGet(n) >> 16) + (uint32)((int32)(int16)vs[n] * (int32)(int16)vte[n]);
				accH[n] = (uint16)(result >> 16);
				accM[n] = (uint16)result;
				vd[n] = AccSat(n, true, 0x8000, 0x7fff);
			}
		case 0x10: // VADD
			{
				for (int n < 8)
				{
					int32 result = (int32)(int16)vs[n] + (int32)(int16)vte[n] + (vcoL[n] != 0 ? 1 : 0);
					accL[n] = (uint16)result;
					vd[n] = Clamp16(result);
				}
				ClearVco(vcoL, vcoH);
			}
		case 0x11: // VSUB
			{
				for (int n < 8)
				{
					int32 result = (int32)(int16)vs[n] - (int32)(int16)vte[n] - (vcoL[n] != 0 ? 1 : 0);
					accL[n] = (uint16)result;
					vd[n] = Clamp16(result);
				}
				ClearVco(vcoL, vcoH);
			}
		case 0x13: // VABS
			for (int n < 8)
			{
				int32 s = (int16)vs[n];
				int32 t = (int16)vte[n];
				if (s < 0)
				{
					if (t == -32768) { accL[n] = 0x8000; vd[n] = 32767; }
					else { accL[n] = (uint16)(-t); vd[n] = (uint16)(-t); }
				}
				else if (s > 0) { accL[n] = (uint16)t; vd[n] = (uint16)t; }
				else { accL[n] = 0; vd[n] = 0; }
			}
		case 0x14: // VADDC
			{
				for (int n < 8)
				{
					uint32 result = (uint32)vs[n] + (uint32)vte[n];
					accL[n] = (uint16)result;
					vcoL[n] = Flag((result >> 16) != 0);
				}
				for (int n < 8) { vcoH[n] = 0; vd[n] = accL[n]; }
			}
		case 0x15: // VSUBC
			{
				for (int n < 8)
				{
					uint32 result = (uint32)vs[n] - (uint32)vte[n];
					accL[n] = (uint16)result;
					vcoL[n] = Flag((result >> 16) != 0);
					vcoH[n] = Flag(result != 0);
				}
				for (int n < 8) vd[n] = accL[n];
			}
		case 0x1d: // VSAR
			{
				uint16* src = null;
				switch (e)
				{
				case 0x8: src = accH;
				case 0x9: src = accM;
				case 0xa: src = accL;
				default:
				}
				for (int n < 8) vd[n] = src != null ? src[n] : 0;
			}
		case 0x20: // VLT
			{
				for (int n < 8)
				{
					int32 s = (int16)vs[n];
					int32 t = (int16)vte[n];
					bool lt = s < t || (s == t && vcoL[n] != 0 && vcoH[n] != 0);
					vccL[n] = Flag(lt);
					accL[n] = lt ? vs[n] : vte[n];
				}
				for (int n < 8) { vccH[n] = 0; vcoL[n] = 0; vcoH[n] = 0; vd[n] = accL[n]; }
			}
		case 0x21: // VEQ
			{
				for (int n < 8)
				{
					bool eq = vcoH[n] == 0 && vs[n] == vte[n];
					vccL[n] = Flag(eq);
					accL[n] = eq ? vs[n] : vte[n];
				}
				for (int n < 8) { vccH[n] = 0; vcoL[n] = 0; vcoH[n] = 0; vd[n] = accL[n]; }
			}
		case 0x22: // VNE
			{
				for (int n < 8)
				{
					bool ne = vs[n] != vte[n] || vcoH[n] != 0;
					vccL[n] = Flag(ne);
					accL[n] = ne ? vs[n] : vte[n];
				}
				for (int n < 8) { vccH[n] = 0; vcoL[n] = 0; vcoH[n] = 0; vd[n] = accL[n]; }
			}
		case 0x23: // VGE
			{
				for (int n < 8)
				{
					int32 s = (int16)vs[n];
					int32 t = (int16)vte[n];
					bool ge = s > t || (s == t && (vcoL[n] == 0 || vcoH[n] == 0));
					vccL[n] = Flag(ge);
					accL[n] = ge ? vs[n] : vte[n];
				}
				for (int n < 8) { vccH[n] = 0; vcoL[n] = 0; vcoH[n] = 0; vd[n] = accL[n]; }
			}
		case 0x24: // VCL
			{
				for (int n < 8)
				{
					uint16 s = vs[n];
					uint16 t = vte[n];
					if (vcoL[n] != 0)
					{
						if (vcoH[n] != 0)
						{
							accL[n] = vccL[n] != 0 ? (uint16)(-(int32)t) : s;
						}
						else
						{
							uint32 full = (uint32)s + (uint32)t;
							uint16 sum = (uint16)full;
							bool carry = (full >> 16) != 0;
							bool le;
							if (vce[n] != 0) le = sum == 0 || !carry;
							else le = sum == 0 && !carry;
							vccL[n] = Flag(le);
							accL[n] = le ? (uint16)(-(int32)t) : s;
						}
					}
					else
					{
						if (vcoH[n] != 0)
						{
							accL[n] = vccH[n] != 0 ? t : s;
						}
						else
						{
							bool ge = (int32)s - (int32)t >= 0;
							vccH[n] = Flag(ge);
							accL[n] = ge ? t : s;
						}
					}
				}
				for (int n < 8) { vcoL[n] = 0; vcoH[n] = 0; vce[n] = 0; vd[n] = accL[n]; }
			}
		case 0x25: // VCH
			{
				for (int n < 8)
				{
					int32 s = (int16)vs[n];
					int32 t = (int16)vte[n];
					if ((s ^ t) < 0)
					{
						int32 result = (int32)(int16)(s + t);
						accL[n] = result <= 0 ? (uint16)(-t) : vs[n];
						vccL[n] = Flag(result <= 0);
						vccH[n] = Flag(t < 0);
						vcoL[n] = 0xffff;
						vcoH[n] = Flag(result != 0 && vs[n] != (vte[n] ^ 0xffff));
						vce[n] = Flag(result == -1);
					}
					else
					{
						int32 result = (int32)(int16)(s - t);
						accL[n] = result >= 0 ? vte[n] : vs[n];
						vccL[n] = Flag(t < 0);
						vccH[n] = Flag(result >= 0);
						vcoL[n] = 0;
						vcoH[n] = Flag(result != 0 && vs[n] != (vte[n] ^ 0xffff));
						vce[n] = 0;
					}
				}
				for (int n < 8) vd[n] = accL[n];
			}
		case 0x26: // VCR
			{
				for (int n < 8)
				{
					int32 s = (int16)vs[n];
					int32 t = (int16)vte[n];
					if ((s ^ t) < 0)
					{
						vccH[n] = Flag(t < 0);
						bool le = s + t + 1 <= 0;
						vccL[n] = Flag(le);
						accL[n] = le ? (uint16)(~(uint32)vte[n]) : vs[n];
					}
					else
					{
						vccL[n] = Flag(t < 0);
						bool ge = s - t >= 0;
						vccH[n] = Flag(ge);
						accL[n] = ge ? vte[n] : vs[n];
					}
				}
				for (int n < 8) { vcoL[n] = 0; vcoH[n] = 0; vce[n] = 0; vd[n] = accL[n]; }
			}
		case 0x27: // VMRG
			{
				for (int n < 8) accL[n] = vccL[n] != 0 ? vs[n] : vte[n];
				for (int n < 8) { vcoH[n] = 0; vcoL[n] = 0; vd[n] = accL[n]; }
			}
		case 0x28: // VAND
			{
				for (int n < 8) accL[n] = vs[n] & vte[n];
				for (int n < 8) vd[n] = accL[n];
			}
		case 0x29: // VNAND
			{
				for (int n < 8) accL[n] = (uint16)~(vs[n] & vte[n]);
				for (int n < 8) vd[n] = accL[n];
			}
		case 0x2a: // VOR
			{
				for (int n < 8) accL[n] = vs[n] | vte[n];
				for (int n < 8) vd[n] = accL[n];
			}
		case 0x2b: // VNOR
			{
				for (int n < 8) accL[n] = (uint16)~(vs[n] | vte[n]);
				for (int n < 8) vd[n] = accL[n];
			}
		case 0x2c: // VXOR
			{
				for (int n < 8) accL[n] = vs[n] ^ vte[n];
				for (int n < 8) vd[n] = accL[n];
			}
		case 0x2d: // VNXOR
			{
				for (int n < 8) accL[n] = (uint16)~(vs[n] ^ vte[n]);
				for (int n < 8) vd[n] = accL[n];
			}
		case 0x30, 0x31: // VRCP VRCPL
			{
				int32 result = 0;
				bool l = func == 0x31;
				int32 input = (l && mDivDp) ? (int32)(((uint32)(int32)mDivIn << 16) | vt[e & 7]) : (int32)(int16)vt[e & 7];
				int32 mask = input >> 31;
				int32 data = input ^ mask;
				if (input > -32768) data -= mask;
				if (data == 0)
				{
					result = 0x7fff'ffff;
				}
				else if (input == -32768)
				{
					result = (int32)0xffff'0000;
				}
				else
				{
					uint32 shift = CountLeadingZeros((uint32)data);
					uint32 index = (uint32)(((uint64)(uint32)data << (int)shift & 0x7fc0'0000UL) >> 22);
					result = sReciprocals[index];
					result = (0x10000 | result) << 14;
					result = (result >> (int)(31 - shift)) ^ mask;
				}
				mDivDp = false;
				mDivOut = (int16)(result >> 16);
				for (int n < 8) accL[n] = vte[n];
				vd[de] = (uint16)result;
			}
		case 0x32, 0x36: // VRCPH VRSQH
			{
				for (int n < 8) accL[n] = vte[n];
				mDivDp = true;
				mDivIn = (int16)vt[e & 7];
				vd[de] = (uint16)mDivOut;
			}
		case 0x33: // VMOV
			{
				vd[de] = vte[de];
				for (int n < 8) accL[n] = vte[n];
			}
		case 0x34, 0x35: // VRSQ VRSQL
			{
				int32 result = 0;
				bool l = func == 0x35;
				int32 input = (l && mDivDp) ? (int32)(((uint32)(int32)mDivIn << 16) | vt[e & 7]) : (int32)(int16)vt[e & 7];
				int32 mask = input >> 31;
				int32 data = input ^ mask;
				if (input > -32768) data -= mask;
				if (data == 0)
				{
					result = 0x7fff'ffff;
				}
				else if (input == -32768)
				{
					result = (int32)0xffff'0000;
				}
				else
				{
					uint32 shift = CountLeadingZeros((uint32)data);
					uint32 index = (uint32)(((uint64)(uint32)data << (int)shift & 0x7fc0'0000UL) >> 22);
					result = sInvSqrt[(index & 0x1fe) | (shift & 1)];
					result = (0x10000 | result) << 14;
					result = (result >> (int)((31 - shift) >> 1)) ^ mask;
				}
				mDivDp = false;
				mDivOut = (int16)(result >> 16);
				for (int n < 8) accL[n] = vte[n];
				vd[de] = (uint16)result;
			}
		case 0x37, 0x3f: // VNOP VNULL
		default: // VZERO (VSUT VADDB VSUBB VACCB VSUCB VSAD VSAC VSUM ... VEXTT VINST etc.)
			for (int n < 8)
			{
				int32 result = (int32)(int16)vs[n] + (int32)(int16)vte[n];
				accL[n] = (uint16)result;
				vd[n] = 0;
			}
		}
	}

	[DisableChecks, Inline] static void ClearVco(uint16* vcoL, uint16* vcoH)
	{
		for (int n < 8) { vcoL[n] = 0; vcoH[n] = 0; }
	}

	// ---- LWC2 / SWC2 ----
	// RSP::interpreterLWC2
	[DisableChecks] void ExecLwc2(uint32 op)
	{
		let rs = mR[(op >> 21) & 31];
		let vtn = (op >> 16) & 31;
		let e = (op >> 7) & 15;
		let imm = ((int32)(op << 25)) >> 25; // i7
		uint16* vt = mV + vtn * 8;

		switch ((op >> 11) & 0x1f)
		{
		case 0x00: // LBV
			{
				uint32 address = rs + (uint32)imm;
				SetB(vt, e, DmRead8(address));
			}
		case 0x01: // LSV
			{
				uint32 address = rs + (uint32)(imm * 2);
				uint32 end = Math.Min(e + 2, 16U);
				for (uint32 offset = e; offset < end; offset++) SetB(vt, offset & 15, DmRead8(address++));
			}
		case 0x02: // LLV
			{
				uint32 address = rs + (uint32)(imm * 4);
				uint32 end = Math.Min(e + 4, 16U);
				for (uint32 offset = e; offset < end; offset++) SetB(vt, offset & 15, DmRead8(address++));
			}
		case 0x03: // LDV
			{
				uint32 address = rs + (uint32)(imm * 8);
				uint32 end = Math.Min(e + 8, 16U);
				for (uint32 offset = e; offset < end; offset++) SetB(vt, offset & 15, DmRead8(address++));
			}
		case 0x04: // LQV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 end = Math.Min((uint32)(16 + e - (address & 15)), 16U);
				if (e == 0 && (address & 15) == 0)
				{
					let p = mDm + (address & 0xfff);
					for (int n < 8) vt[n] = (uint16)(((uint32)p[2 * n] << 8) | p[2 * n + 1]);
				}
				else
				{
					for (uint32 offset = e; offset < end; offset++) SetB(vt, offset & 15, DmRead8(address++));
				}
			}
		case 0x05: // LRV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 index = e;
				uint32 start = 16 - ((address & 15) - index);
				address &= ~15U;
				for (uint32 offset = start; offset < 16; offset++) SetB(vt, offset & 15, DmRead8(address++));
			}
		case 0x06: // LPV
			{
				uint32 address = rs + (uint32)(imm * 8);
				uint32 index = (address & 7) - e;
				address &= ~7U;
				for (uint32 offset = 0; offset < 8; offset++)
					vt[offset] = (uint16)(DmRead8(address + ((index + offset) & 15)) << 8);
			}
		case 0x07: // LUV
			{
				uint32 address = rs + (uint32)(imm * 8);
				uint32 index = (address & 7) - e;
				address &= ~7U;
				for (uint32 offset = 0; offset < 8; offset++)
					vt[offset] = (uint16)(DmRead8(address + ((index + offset) & 15)) << 7);
			}
		case 0x08: // LHV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 index = (address & 7) - e;
				address &= ~7U;
				for (uint32 offset = 0; offset < 8; offset++)
					vt[offset] = (uint16)(DmRead8(address + ((index + offset * 2) & 15)) << 7);
			}
		case 0x09: // LFV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 index = (address & 7) - e;
				address &= ~7U;
				uint32 end = Math.Min(e + 8, 16U);
				uint16[8] tmp = ?;
				for (uint32 offset = 0; offset < 4; offset++)
				{
					tmp[offset + 0] = (uint16)(DmRead8(address + ((index + offset * 4 + 0) & 15)) << 7);
					tmp[offset + 4] = (uint16)(DmRead8(address + ((index + offset * 4 + 8) & 15)) << 7);
				}
				for (uint32 offset = e; offset < end; offset++) SetB(vt, offset, GetB(&tmp[0], offset));
			}
		case 0x0b: // LTV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 begin = address & ~7U;
				address = begin + ((e + (address & 8)) & 15);
				uint32 vtbase = vtn & ~7U;
				uint32 vtoff = e >> 1;
				for (uint32 i = 0; i < 8; i++)
				{
					uint16* reg = mV + (vtbase + vtoff) * 8;
					SetB(reg, i * 2 + 0, DmRead8(address++));
					if (address == begin + 16) address = begin;
					SetB(reg, i * 2 + 1, DmRead8(address++));
					if (address == begin + 16) address = begin;
					vtoff = (vtoff + 1) & 7;
				}
			}
		default: // 0x0a LWV is not present on the N64 RSP
		}
	}

	// RSP::interpreterSWC2
	[DisableChecks] void ExecSwc2(uint32 op)
	{
		let rs = mR[(op >> 21) & 31];
		let vtn = (op >> 16) & 31;
		let e = (op >> 7) & 15;
		let imm = ((int32)(op << 25)) >> 25; // i7
		uint16* vt = mV + vtn * 8;

		switch ((op >> 11) & 0x1f)
		{
		case 0x00: // SBV
			{
				uint32 address = rs + (uint32)imm;
				DmWrite8(address, GetB(vt, e));
			}
		case 0x01: // SSV
			{
				uint32 address = rs + (uint32)(imm * 2);
				for (uint32 offset = e; offset < e + 2; offset++) DmWrite8(address++, GetB(vt, offset & 15));
			}
		case 0x02: // SLV
			{
				uint32 address = rs + (uint32)(imm * 4);
				for (uint32 offset = e; offset < e + 4; offset++) DmWrite8(address++, GetB(vt, offset & 15));
			}
		case 0x03: // SDV
			{
				uint32 address = rs + (uint32)(imm * 8);
				for (uint32 offset = e; offset < e + 8; offset++) DmWrite8(address++, GetB(vt, offset & 15));
			}
		case 0x04: // SQV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 end = e + (16 - (address & 15));
				if (e == 0 && (address & 15) == 0)
				{
					let p = mDm + (address & 0xfff);
					for (int n < 8) { p[2 * n] = (uint8)(vt[n] >> 8); p[2 * n + 1] = (uint8)vt[n]; }
				}
				else
				{
					for (uint32 offset = e; offset < end; offset++) DmWrite8(address++, GetB(vt, offset & 15));
				}
			}
		case 0x05: // SRV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 end = e + (address & 15);
				uint32 b = 16 - (address & 15);
				address &= ~15U;
				for (uint32 offset = e; offset < end; offset++) DmWrite8(address++, GetB(vt, (offset + b) & 15));
			}
		case 0x06: // SPV
			{
				uint32 address = rs + (uint32)(imm * 8);
				for (uint32 offset = e; offset < e + 8; offset++)
				{
					if ((offset & 15) < 8) DmWrite8(address++, GetB(vt, (offset & 7) << 1));
					else DmWrite8(address++, (uint32)vt[offset & 7] >> 7);
				}
			}
		case 0x07: // SUV
			{
				uint32 address = rs + (uint32)(imm * 8);
				for (uint32 offset = e; offset < e + 8; offset++)
				{
					if ((offset & 15) < 8) DmWrite8(address++, (uint32)vt[offset & 7] >> 7);
					else DmWrite8(address++, GetB(vt, (offset & 7) << 1));
				}
			}
		case 0x08: // SHV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 index = address & 7;
				address &= ~7U;
				for (uint32 offset = 0; offset < 8; offset++)
				{
					uint32 byte = e + offset * 2;
					uint32 value = GetB(vt, (byte + 0) & 15) << 1 | GetB(vt, (byte + 1) & 15) >> 7;
					DmWrite8(address + ((index + offset * 2) & 15), value);
				}
			}
		case 0x09: // SFV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 b = address & 7;
				address &= ~7U;
				int i0 = -1, i1 = -1, i2 = -1, i3 = -1;
				switch (e)
				{
				case 0, 15: i0 = 0; i1 = 1; i2 = 2; i3 = 3;
				case 1: i0 = 6; i1 = 7; i2 = 4; i3 = 5;
				case 4: i0 = 1; i1 = 2; i2 = 3; i3 = 0;
				case 5: i0 = 7; i1 = 4; i2 = 5; i3 = 6;
				case 8: i0 = 4; i1 = 5; i2 = 6; i3 = 7;
				case 11: i0 = 3; i1 = 0; i2 = 1; i3 = 2;
				case 12: i0 = 5; i1 = 6; i2 = 7; i3 = 4;
				default:
				}
				DmWrite8(address + ((b + 0) & 15), i0 < 0 ? 0 : (uint32)vt[i0] >> 7);
				DmWrite8(address + ((b + 4) & 15), i1 < 0 ? 0 : (uint32)vt[i1] >> 7);
				DmWrite8(address + ((b + 8) & 15), i2 < 0 ? 0 : (uint32)vt[i2] >> 7);
				DmWrite8(address + ((b + 12) & 15), i3 < 0 ? 0 : (uint32)vt[i3] >> 7);
			}
		case 0x0a: // SWV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 b = address & 7;
				address &= ~7U;
				for (uint32 offset = e; offset < e + 16; offset++) DmWrite8(address + (b++ & 15), GetB(vt, offset & 15));
			}
		case 0x0b: // STV
			{
				uint32 address = rs + (uint32)(imm * 16);
				uint32 start = vtn & ~7U;
				uint32 end = start + 8;
				uint32 element = 16 - (e & ~1U);
				uint32 b = (address & 7) - (e & ~1U);
				address &= ~7U;
				for (uint32 offset = start; offset < end; offset++)
				{
					uint16* reg = mV + offset * 8;
					DmWrite8(address + (b++ & 15), GetB(reg, element++ & 15));
					DmWrite8(address + (b++ & 15), GetB(reg, element++ & 15));
				}
			}
		default:
		}
	}
}
