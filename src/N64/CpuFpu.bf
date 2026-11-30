// Ported from ares (ISC license), ares/n64/cpu/{interpreter-fpu.cpp,interpreter-cop2.cpp,algorithms.cpp (float part)}
// Copyright (c) 2004-2025 ares team, Near et al. See ../../LICENSE-ares.txt
//
// IEEE environment (ares uses nall float_env = <cfenv> / MXCSR):
//   * rounding direction of the host SSE unit (used by + - * / sqrt, double->float, int->float): set through the UCRT
//     function _controlfp_s (it programs MXCSR on x64), only when FCSR.RM changes (CTC1) and at power.
//   * exception flags (inexact, underflow, overflow, divide-by-zero, invalid): _clearfp() before the arithmetic and
//     _statusfp() after it, like fenv.clearExcept()/fenv.testExcept() in ares. The three functions are resolved by the
//     linker from the CRT that Beef already links ([CLink], no extra [Import] needed).
//   * ares' roundNearest/Ceil/Floor/Trunc/Current use SSE4.1 ROUNDSS/ROUNDSD (which raise "inexact" when the value changes).
//     Here they are done in software on a double (exact for float and for |x| < 2^53) and raise the same inexact flag
//     through mSoftExc, which is merged into the hardware flags by FenvTest(). The rounding direction for "current" is
//     FCSR.RM itself.
//   * The operands are read inside the measured region and the result is stored to a field (mTmpF32/F64/I64) before the
//     flags are read, so the optimizer cannot move the arithmetic across the _clearfp/_statusfp calls.
using System;

namespace BeefEmu.N64;

extension Cpu
{
	[CLink, CallingConvention(.Cdecl)] static extern uint32 _clearfp();
	[CLink, CallingConvention(.Cdecl)] static extern uint32 _statusfp();
	[CLink, CallingConvention(.Cdecl)] static extern int32 _controlfp_s(uint32* current, uint32 newControl, uint32 mask);

	// exception flag bits as returned by _statusfp (_SW_*)
	const int FE_INEXACT = 0x01;
	const int FE_UNDERFLOW = 0x02;
	const int FE_OVERFLOW = 0x04;
	const int FE_DIVBYZERO = 0x08;
	const int FE_INVALID = 0x10;

	int mSoftExc;
	float mTmpF32;
	double mTmpF64;
	int64 mTmpI64;

	void FenvClear()
	{
		_clearfp();
		mSoftExc = 0;
	}

	int FenvTest()
	{
		return (int)(_statusfp() & 0x1fU) | mSoftExc;
	}

	// mode: 0 nearest, 1 toward zero, 2 upward, 3 downward (FCSR.RM encoding)
	void FenvSetRound(int mode)
	{
		uint32 rc = 0;
		switch (mode)
		{
		case 1: rc = 0x300; // _RC_CHOP
		case 2: rc = 0x200; // _RC_UP
		case 3: rc = 0x100; // _RC_DOWN
		default: rc = 0;    // _RC_NEAR
		}
		uint32 current = 0;
		_controlfp_s(&current, rc, 0x300);
	}

	// ---------------------------------------------------------------------------------------------------------------
	// bit casts and classification

	[Inline] static float F32(uint32 b) { var v = b; return *(float*)&v; }
	[Inline] static uint32 F32Bits(float f) { var v = f; return *(uint32*)&v; }
	[Inline] static double F64(uint64 b) { var v = b; return *(double*)&v; }
	[Inline] static uint64 F64Bits(double f) { var v = f; return *(uint64*)&v; }

	const int FP_NORMAL = 0;
	const int FP_ZERO = 1;
	const int FP_SUBNORMAL = 2;
	const int FP_INFINITE = 3;
	const int FP_NAN = 4;

	static int Classify32(float f)
	{
		uint32 b = F32Bits(f);
		uint32 e = (b >> 23) & 0xff, m = b & 0x7f'ffff;
		if (e == 0xff) return m == 0 ? FP_INFINITE : FP_NAN;
		if (e == 0) return m == 0 ? FP_ZERO : FP_SUBNORMAL;
		return FP_NORMAL;
	}

	static int Classify64(double f)
	{
		uint64 b = F64Bits(f);
		uint64 e = (b >> 52) & 0x7ff, m = b & 0xf'ffff'ffff'ffffUL;
		if (e == 0x7ff) return m == 0 ? FP_INFINITE : FP_NAN;
		if (e == 0) return m == 0 ? FP_ZERO : FP_SUBNORMAL;
		return FP_NORMAL;
	}

	// ares snan(): bit 22 / bit 51 (MIPS legacy NaN encoding)
	[Inline] static bool Snan32(float f) => (F32Bits(f) & (1U << 22)) != 0;
	[Inline] static bool Snan64(double f) => (F64Bits(f) & (1UL << 51)) != 0;
	[Inline] static bool IsNan32(float f) => Classify32(f) == FP_NAN;
	[Inline] static bool IsNan64(double f) => Classify64(f) == FP_NAN;

	// ---------------------------------------------------------------------------------------------------------------
	// FPU register file views (ares fgr_t / fgr_s / fgr_d). FR = scc.status.floatingPointMode.

	// fgr_t<s32> / fgr_t<u32>
	uint32 GetT32(int i)
	{
		if (scc.status.floatingPointMode) return (uint32)fpu.r[i];
		if ((i & 1) != 0) return (uint32)(fpu.r[i & ~1] >> 32);
		return (uint32)fpu.r[i & ~1];
	}

	void SetT32(int i, uint32 v)
	{
		if (scc.status.floatingPointMode) fpu.r[i] = (fpu.r[i] & 0xffff'ffff'0000'0000UL) | v;
		else if ((i & 1) != 0) fpu.r[i & ~1] = (fpu.r[i & ~1] & 0xffff'ffffUL) | ((uint64)v << 32);
		else fpu.r[i & ~1] = (fpu.r[i & ~1] & 0xffff'ffff'0000'0000UL) | v;
	}

	// fgr_s<s32>
	uint32 GetS32(int i)
	{
		if (scc.status.floatingPointMode) return (uint32)fpu.r[i];
		return (uint32)fpu.r[i & ~1];
	}

	// fgr_d<s32> / fgr_d<f32>: upper half is cleared
	[Inline] void SetD32(int i, uint32 v) { fpu.r[i] = v; }

	// fgr_t<f32> (no FR check in ares)
	[Inline] float GetTF(int i) => F32((uint32)fpu.r[i]);
	// fgr_s<f32>
	float GetSF(int i)
	{
		if (scc.status.floatingPointMode) return F32((uint32)fpu.r[i]);
		return F32((uint32)fpu.r[i & ~1]);
	}
	[Inline] void SetDF(int i, float f) { fpu.r[i] = F32Bits(f); }

	// fgr_t<s64> / fgr_s<s64> / fgr_t<u64> / fgr_s<u64>
	uint64 GetT64(int i)
	{
		if (scc.status.floatingPointMode) return fpu.r[i];
		return fpu.r[i & ~1];
	}

	void SetT64(int i, uint64 v)
	{
		if (scc.status.floatingPointMode) fpu.r[i] = v;
		else fpu.r[i & ~1] = v;
	}

	// fgr_d<s64>
	[Inline] void SetD64(int i, uint64 v) { fpu.r[i] = v; }

	// fgr_t<f64> / fgr_d<f64>
	[Inline] double GetTD(int i) => F64(fpu.r[i]);
	// fgr_s<f64>
	double GetSD(int i)
	{
		if (scc.status.floatingPointMode) return F64(fpu.r[i]);
		return F64(fpu.r[i & ~1]);
	}
	[Inline] void SetDD(int i, double f) { fpu.r[i] = F64Bits(f); }

	// ---------------------------------------------------------------------------------------------------------------
	// control registers

	// FPU csr flag/enable/cause bytes use the x86 layout of ares ExceptionBits; these convert from/to the architectural
	// order (inexact, underflow, overflow, divide-by-zero, invalid) = bits 0..4
	static uint32 ExcBitsOut(uint8 v)
	{
		return ((uint32)(v >> CpuFpuCsr.InexactBit) & 1)
			| (((uint32)(v >> CpuFpuCsr.UnderflowBit) & 1) << 1)
			| (((uint32)(v >> CpuFpuCsr.OverflowBit) & 1) << 2)
			| (((uint32)(v >> CpuFpuCsr.DivisionByZeroBit) & 1) << 3)
			| (((uint32)(v >> CpuFpuCsr.InvalidOperationBit) & 1) << 4);
	}

	static uint8 ExcBitsIn(uint32 b)
	{
		return (uint8)((((b >> 0) & 1) << CpuFpuCsr.InexactBit)
			| (((b >> 1) & 1) << CpuFpuCsr.UnderflowBit)
			| (((b >> 2) & 1) << CpuFpuCsr.OverflowBit)
			| (((b >> 3) & 1) << CpuFpuCsr.DivisionByZeroBit)
			| (((b >> 4) & 1) << CpuFpuCsr.InvalidOperationBit));
	}

	const uint8 CsrInvalid = 1 << CpuFpuCsr.InvalidOperationBit;
	const uint8 CsrDivZero = 1 << CpuFpuCsr.DivisionByZeroBit;
	const uint8 CsrOverflow = 1 << CpuFpuCsr.OverflowBit;
	const uint8 CsrUnderflow = 1 << CpuFpuCsr.UnderflowBit;
	const uint8 CsrInexact = 1 << CpuFpuCsr.InexactBit;
	const uint8 CsrUnimplemented = 1 << CpuFpuCsr.UnimplementedOperationBit;

	public uint32 GetControlRegisterFPU(int index)
	{
		uint32 data = 0;
		switch (index & 31)
		{
		case 0: // coprocessor revision identifier
			data = CpuFpu.CoprocessorRevision | ((uint32)CpuFpu.CoprocessorImplementation << 8);
		case 31: // control / status register
			data = (uint32)(fpu.csr.roundMode & 3);
			data |= ExcBitsOut(fpu.csr.flag) << 2;
			data |= ExcBitsOut(fpu.csr.enable) << 7;
			data |= ExcBitsOut(fpu.csr.cause) << 12;
			if ((fpu.csr.cause & CsrUnimplemented) != 0) data |= 1U << 17;
			if (fpu.csr.compare) data |= 1U << 23;
			if (fpu.csr.flushSubnormals) data |= 1U << 24;
		}
		return data;
	}

	public void SetControlRegisterFPU(int index, uint32 data)
	{
		switch (index & 31)
		{
		case 0: // coprocessor revision identifier (read-only)
			break;
		case 31: // control / status register
		{
			uint8 roundModePrevious = fpu.csr.roundMode;
			fpu.csr.roundMode = (uint8)(data & 3);
			fpu.csr.flag = ExcBitsIn((data >> 2) & 0x1f);
			fpu.csr.enable = ExcBitsIn((data >> 7) & 0x1f);
			fpu.csr.cause = ExcBitsIn((data >> 12) & 0x1f);
			if (((data >> 17) & 1) != 0) fpu.csr.cause |= CsrUnimplemented;
			fpu.csr.compare = ((data >> 23) & 1) != 0;
			fpu.csr.flushSubnormals = ((data >> 24) & 1) != 0;

			if (fpu.csr.roundMode != roundModePrevious) FenvSetRound(fpu.csr.roundMode);

			uint8 c = fpu.csr.cause, e = fpu.csr.enable;
			if ((c & CsrInexact) != 0 && (e & CsrInexact) != 0) { ExcFloatingPoint(); return; }
			if ((c & CsrUnderflow) != 0 && (e & CsrUnderflow) != 0) { ExcFloatingPoint(); return; }
			if ((c & CsrOverflow) != 0 && (e & CsrOverflow) != 0) { ExcFloatingPoint(); return; }
			if ((c & CsrDivZero) != 0 && (e & CsrDivZero) != 0) { ExcFloatingPoint(); return; }
			if ((c & CsrInvalid) != 0 && (e & CsrInvalid) != 0) { ExcFloatingPoint(); return; }
			if ((c & CsrUnimplemented) != 0) { ExcFloatingPoint(); return; }
		}
		}
	}

	// ---------------------------------------------------------------------------------------------------------------
	// exception helpers

	// ares fpeXxx(): sets cause; returns true if the exception is enabled (must be raised), else sets the flag
	bool Fpe(uint8 bit)
	{
		fpu.csr.cause |= bit;
		if ((fpu.csr.enable & bit) != 0) return true;
		fpu.csr.flag |= bit;
		return false;
	}

	bool FpeUnimplemented()
	{
		fpu.csr.cause |= CsrUnimplemented;
		return true;
	}

	// ares checkFPUExceptions<CVT>
	bool CheckFpuExceptions(bool cvt)
	{
		int exc = FenvTest();
		if (exc == 0) return false;

		if (cvt)
		{
			if ((exc & FE_INVALID) != 0)
			{
				if (FpeUnimplemented()) ExcFloatingPoint();
				return true;
			}
		}

		if ((exc & FE_UNDERFLOW) != 0)
		{
			if (!fpu.csr.flushSubnormals || (fpu.csr.enable & CsrUnderflow) != 0 || (fpu.csr.enable & CsrInexact) != 0)
			{
				if (FpeUnimplemented()) ExcFloatingPoint();
				return true;
			}
		}

		bool raise = false;
		if ((exc & FE_DIVBYZERO) != 0) { if (Fpe(CsrDivZero)) raise = true; }
		if ((exc & FE_INEXACT) != 0) { if (Fpe(CsrInexact)) raise = true; }
		if ((exc & FE_UNDERFLOW) != 0) { if (Fpe(CsrUnderflow)) raise = true; }
		if ((exc & FE_OVERFLOW) != 0) { if (Fpe(CsrOverflow)) raise = true; }
		if ((exc & FE_INVALID) != 0) { if (Fpe(CsrInvalid)) raise = true; }
		if (raise) ExcFloatingPoint();
		return raise;
	}

	bool FpuCheckStart()
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return false; }
		fpu.csr.cause = 0;
		return true;
	}

	// ares fpuCheckInput (class/snan of one operand)
	bool FpuCheckInputClass(int cls, bool snan)
	{
		switch (cls)
		{
		case FP_SUBNORMAL:
			if (FpeUnimplemented()) { ExcFloatingPoint(); return false; }
			return true;
		case FP_NAN:
			if (snan ? Fpe(CsrInvalid) : FpeUnimplemented()) { ExcFloatingPoint(); return false; }
			return true;
		}
		return true;
	}

	bool FpuCheckInput32(float f) => FpuCheckInputClass(Classify32(f), Snan32(f));
	bool FpuCheckInput64(double f) => FpuCheckInputClass(Classify64(f), Snan64(f));

	// ares fpuCheckInputs
	bool FpuCheckInputsClass(int cl1, bool sn1, int cl2, bool sn2)
	{
		if ((cl1 == FP_NAN && !sn1) || (cl2 == FP_NAN && !sn2))
		{
			if (FpeUnimplemented()) { ExcFloatingPoint(); return false; }
		}
		if (cl1 == FP_SUBNORMAL || cl2 == FP_SUBNORMAL)
		{
			if (FpeUnimplemented()) { ExcFloatingPoint(); return false; }
		}
		if ((cl1 == FP_NAN && sn1) || (cl2 == FP_NAN && sn2))
		{
			if (Fpe(CsrInvalid)) { ExcFloatingPoint(); return false; }
		}
		return true;
	}

	bool FpuCheckInputs32(float a, float b) => FpuCheckInputsClass(Classify32(a), Snan32(a), Classify32(b), Snan32(b));
	bool FpuCheckInputs64(double a, double b) => FpuCheckInputsClass(Classify64(a), Snan64(a), Classify64(b), Snan64(b));

	// ares fpuFlushResult (roundMode in FCSR.RM encoding)
	float FlushResult32(float f)
	{
		uint32 sign = F32Bits(f) & 0x8000'0000U;
		switch (fpu.csr.roundMode)
		{
		case 0, 1: return F32(sign);                                   // RN, RZ: copysign(0, f)
		case 2: return sign != 0 ? F32(0x8000'0000U) : F32(0x0080'0000U); // RP
		default: return sign != 0 ? F32(0x8080'0000U) : F32(0);          // RM
		}
	}

	double FlushResult64(double f)
	{
		uint64 sign = F64Bits(f) & 0x8000'0000'0000'0000UL;
		switch (fpu.csr.roundMode)
		{
		case 0, 1: return F64(sign);
		case 2: return sign != 0 ? F64(0x8000'0000'0000'0000UL) : F64(0x0010'0000'0000'0000UL);
		default: return sign != 0 ? F64(0x8010'0000'0000'0000UL) : F64(0);
		}
	}

	bool FpuCheckOutput32(ref float f)
	{
		switch (Classify32(f))
		{
		case FP_SUBNORMAL:
			if (!fpu.csr.flushSubnormals || (fpu.csr.enable & CsrUnderflow) != 0 || (fpu.csr.enable & CsrInexact) != 0)
			{
				if (FpeUnimplemented()) ExcFloatingPoint();
				return false;
			}
			Fpe(CsrUnderflow);
			Fpe(CsrInexact);
			f = FlushResult32(f);
			return true;
		case FP_NAN:
			f = F32(0x7fbf'ffffU);
			return true;
		}
		return true;
	}

	bool FpuCheckOutput64(ref double f)
	{
		switch (Classify64(f))
		{
		case FP_SUBNORMAL:
			if (!fpu.csr.flushSubnormals || (fpu.csr.enable & CsrUnderflow) != 0 || (fpu.csr.enable & CsrInexact) != 0)
			{
				if (FpeUnimplemented()) ExcFloatingPoint();
				return false;
			}
			Fpe(CsrUnderflow);
			Fpe(CsrInexact);
			f = FlushResult64(f);
			return true;
		case FP_NAN:
			f = F64(0x7ff7'ffff'ffff'ffffUL);
			return true;
		}
		return true;
	}

	// ares fpuCheckInputConv<s32>/<s64> for f32 and f64 sources (limit: 2^31 for W, 2^53 for L)
	bool FpuCheckInputConvW(double f, int cls)
	{
		switch (cls)
		{
		case FP_SUBNORMAL, FP_INFINITE, FP_NAN:
			if (FpeUnimplemented()) { ExcFloatingPoint(); return false; }
		}
		if ((f >= 2147483648.0 || f < -2147483648.0) && FpeUnimplemented()) { ExcFloatingPoint(); return false; }
		return true;
	}

	bool FpuCheckInputConvL(double f, int cls)
	{
		switch (cls)
		{
		case FP_SUBNORMAL, FP_INFINITE, FP_NAN:
			if (FpeUnimplemented()) { ExcFloatingPoint(); return false; }
		}
		if ((f >= 9007199254740992.0 || f <= -9007199254740992.0) && FpeUnimplemented()) { ExcFloatingPoint(); return false; }
		return true;
	}

	// ---------------------------------------------------------------------------------------------------------------
	// rounding (algorithms.cpp). mode: 0 nearest-even, 1 toward zero, 2 ceil (upward), 3 floor (downward). Raises inexact
	// when the value changes, like ROUNDSS/ROUNDSD without the suppress-exception bit.

	double RoundD(double x, int mode)
	{
		double r;
		switch (mode)
		{
		case 0:
			double f = Math.Floor(x);
			double d = x - f;
			if (d < 0.5) r = f;
			else if (d > 0.5) r = f + 1.0;
			else
			{
				double h = f * 0.5;
				r = (h == Math.Floor(h)) ? f : f + 1.0;
			}
		case 1:
			r = x < 0.0 ? Math.Ceiling(x) : Math.Floor(x);
		case 2:
			r = Math.Ceiling(x);
		default:
			r = Math.Floor(x);
		}
		if (r != x) mSoftExc |= FE_INEXACT;
		return r;
	}

	// ---------------------------------------------------------------------------------------------------------------
	// arithmetic. fmt: 0 = single, 1 = double. op: 0 add, 1 sub, 2 mul, 3 div

	void FpuArith(int fd, int fs, int ft, bool dbl, int op)
	{
		if (!FpuCheckStart()) return;
		if (!dbl)
		{
			if (!FpuCheckInputs32(GetSF(fs), GetTF(ft))) return;
			FenvClear();
			switch (op)
			{
			case 0: mTmpF32 = GetSF(fs) + GetTF(ft);
			case 1: mTmpF32 = GetSF(fs) - GetTF(ft);
			case 2: mTmpF32 = GetSF(fs) * GetTF(ft);
			default: mTmpF32 = GetSF(fs) / GetTF(ft);
			}
			if (CheckFpuExceptions(false)) return;
			float ffd = mTmpF32;
			if (!FpuCheckOutput32(ref ffd)) return;
			SetDF(fd, ffd);
		}
		else
		{
			if (!FpuCheckInputs64(GetSD(fs), GetTD(ft))) return;
			FenvClear();
			switch (op)
			{
			case 0: mTmpF64 = GetSD(fs) + GetTD(ft);
			case 1: mTmpF64 = GetSD(fs) - GetTD(ft);
			case 2: mTmpF64 = GetSD(fs) * GetTD(ft);
			default: mTmpF64 = GetSD(fs) / GetTD(ft);
			}
			if (CheckFpuExceptions(false)) return;
			double ffd = mTmpF64;
			if (!FpuCheckOutput64(ref ffd)) return;
			SetDD(fd, ffd);
		}
		switch (op)
		{
		case 0, 1: Step((3 - 1) * 2);
		case 2: Step(dbl ? (8 - 1) * 2U : (5 - 1) * 2U);
		default: Step(dbl ? (58 - 1) * 2U : (29 - 1) * 2U);
		}
	}

	void FABS_S(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		float ffs = GetSF(fs);
		if (!FpuCheckInput32(ffs)) return;
		float ffd = Math.Abs(ffs);
		if (!FpuCheckOutput32(ref ffd)) return;
		SetDF(fd, ffd);
	}

	void FABS_D(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		double ffs = GetSD(fs);
		if (!FpuCheckInput64(ffs)) return;
		double ffd = Math.Abs(ffs);
		if (!FpuCheckOutput64(ref ffd)) return;
		SetDD(fd, ffd);
	}

	void FNEG_S(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		float ffs = GetSF(fs);
		if (!FpuCheckInput32(ffs)) return;
		FenvClear();
		mTmpF32 = -GetSF(fs);
		if (CheckFpuExceptions(false)) return;
		float ffd = mTmpF32;
		if (!FpuCheckOutput32(ref ffd)) return;
		SetDF(fd, ffd);
	}

	void FNEG_D(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		double ffs = GetSD(fs);
		if (!FpuCheckInput64(ffs)) return;
		FenvClear();
		mTmpF64 = -GetSD(fs);
		if (CheckFpuExceptions(false)) return;
		double ffd = mTmpF64;
		if (!FpuCheckOutput64(ref ffd)) return;
		SetDD(fd, ffd);
	}

	void FSQRT_S(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		if (!FpuCheckInput32(GetSF(fs))) return;
		FenvClear();
		mTmpF32 = Math.Sqrt(GetSF(fs));
		if (CheckFpuExceptions(false)) return;
		float ffd = mTmpF32;
		if (!FpuCheckOutput32(ref ffd)) return;
		SetDF(fd, ffd);
		Step((29 - 1) * 2);
	}

	void FSQRT_D(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		if (!FpuCheckInput64(GetSD(fs))) return;
		FenvClear();
		mTmpF64 = Math.Sqrt(GetSD(fs));
		if (CheckFpuExceptions(false)) return;
		double ffd = mTmpF64;
		if (!FpuCheckOutput64(ref ffd)) return;
		SetDD(fd, ffd);
		Step((58 - 1) * 2);
	}

	// FMOV_S is FMOV_D in ares (copies all 64 bits)
	void FMOV_D(int fd, int fs)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		SetDD(fd, GetSD(fs));
	}

	// ---------------------------------------------------------------------------------------------------------------
	// compares. c = function & 15 (see decoderFPU 0x30..0x3f): quiet = !(c & 8), nanValue = c & 1,
	// op = (c >> 1) & 3 -> 0 none (false), 1 equal, 2 less-than, 3 less-or-equal

	void FpuCompare(int fs, int ft, bool dbl, int c)
	{
		if (!FpuCheckStart()) return;
		bool quiet = (c & 8) == 0;
		bool nanValue = (c & 1) != 0;
		int op = (c >> 1) & 3;
		bool an, bn, asn, bsn;
		bool eq, lt, le;
		if (!dbl)
		{
			float a = GetSF(fs), b = GetTF(ft);
			an = IsNan32(a); bn = IsNan32(b);
			asn = Snan32(a); bsn = Snan32(b);
			eq = a == b; lt = a < b; le = a <= b;
		}
		else
		{
			double a = GetSD(fs), b = GetTD(ft);
			an = IsNan64(a); bn = IsNan64(b);
			asn = Snan64(a); bsn = Snan64(b);
			eq = a == b; lt = a < b; le = a <= b;
		}
		if (an || bn)
		{
			if (an && (!quiet || asn) && Fpe(CsrInvalid)) { ExcFloatingPoint(); return; }
			if (bn && (!quiet || bsn) && Fpe(CsrInvalid)) { ExcFloatingPoint(); return; }
			fpu.csr.compare = nanValue;
			return;
		}
		switch (op)
		{
		case 0: fpu.csr.compare = false;
		case 1: fpu.csr.compare = eq;
		case 2: fpu.csr.compare = lt;
		default: fpu.csr.compare = le;
		}
	}

	// ---------------------------------------------------------------------------------------------------------------
	// conversions

	void FCVT_S_D(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		if (!FpuCheckInput64(GetSD(fs))) return;
		FenvClear();
		mTmpF32 = (float)GetSD(fs);
		if (CheckFpuExceptions(false)) return;
		float ffd = mTmpF32;
		if (!FpuCheckOutput32(ref ffd)) return;
		SetDF(fd, ffd);
		Step((2 - 1) * 2);
	}

	void FCVT_S_W(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		FenvClear();
		mTmpF32 = (float)(int32)GetS32(fs);
		if (CheckFpuExceptions(false)) return;
		float ffd = mTmpF32;
		if (!FpuCheckOutput32(ref ffd)) return;
		SetDF(fd, ffd);
		Step((5 - 1) * 2);
	}

	void FCVT_S_L(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		int64 ffs = (int64)GetT64(fs);
		if (ffs >= 0x0080'0000'0000'0000L || ffs < -0x0080'0000'0000'0000L)
		{
			if (FpeUnimplemented()) ExcFloatingPoint();
			return;
		}
		FenvClear();
		mTmpF32 = (float)(int64)GetT64(fs);
		if (CheckFpuExceptions(false)) return;
		float ffd = mTmpF32;
		if (!FpuCheckOutput32(ref ffd)) return;
		SetDF(fd, ffd);
		Step((5 - 1) * 2);
	}

	void FCVT_D_S(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		if (!FpuCheckInput32(GetSF(fs))) return;
		FenvClear();
		mTmpF64 = (double)GetSF(fs);
		if (CheckFpuExceptions(false)) return;
		double ffd = mTmpF64;
		if (!FpuCheckOutput64(ref ffd)) return;
		SetDD(fd, ffd);
	}

	void FCVT_D_W(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		FenvClear();
		mTmpF64 = (double)(int32)GetS32(fs);
		if (CheckFpuExceptions(false)) return;
		double ffd = mTmpF64;
		if (!FpuCheckOutput64(ref ffd)) return;
		SetDD(fd, ffd);
		Step((5 - 1) * 2);
	}

	void FCVT_D_L(int fd, int fs)
	{
		if (!FpuCheckStart()) return;
		int64 ffs = (int64)GetT64(fs);
		if (ffs >= 0x0080'0000'0000'0000L || ffs < -0x0080'0000'0000'0000L)
		{
			if (FpeUnimplemented()) ExcFloatingPoint();
			return;
		}
		FenvClear();
		mTmpF64 = (double)(int64)GetT64(fs);
		if (CheckFpuExceptions(false)) return;
		double ffd = mTmpF64;
		if (!FpuCheckOutput64(ref ffd)) return;
		SetDD(fd, ffd);
		Step((5 - 1) * 2);
	}

	// FROUND/FTRUNC/FCEIL/FFLOOR/FCVT to W (32-bit) or L (64-bit) from S or D.
	// mode: 0 round, 1 trunc, 2 ceil, 3 floor, 4 cvt (current rounding mode); `post` = the extra "ffd != ffs -> inexact"
	// check done by FROUND_* and FTRUNC_*.
	void FpuToInt(int fd, int fs, bool dbl, bool toLong, int mode)
	{
		if (!FpuCheckStart()) return;
		double ffs;
		int cls;
		if (dbl) { ffs = GetSD(fs); cls = Classify64(ffs); }
		else { float f = GetSF(fs); cls = Classify32(f); ffs = (double)f; }
		if (toLong) { if (!FpuCheckInputConvL(ffs, cls)) return; }
		else { if (!FpuCheckInputConvW(ffs, cls)) return; }

		int rmode = mode == 4 ? (int)fpu.csr.roundMode : mode;
		FenvClear();
		double x = dbl ? GetSD(fs) : (double)GetSF(fs);
		double r = RoundD(x, rmode);
		if (toLong) mTmpI64 = (int64)r;
		else mTmpI64 = (int64)(int32)r;
		// the input was range-checked above and the rounding is done in software (mSoftExc). The compiler evaluates both
		// arms of the ternary above (casts are treated as side-effect free), and (int32) of a value outside int32 range
		// sets the host "invalid" flag, so the host flags of the conversions are noise.
		_clearfp();
		if (CheckFpuExceptions(!toLong)) return;
		int64 ffd = mTmpI64;

		if (mode == 0 || mode == 1)
		{
			bool differs = dbl ? ((double)ffd != ffs) : ((float)ffd != (float)ffs);
			if (differs && Fpe(CsrInexact)) { ExcFloatingPoint(); return; }
		}

		if (toLong) SetD64(fd, (uint64)ffd);
		else SetD32(fd, (uint32)ffd);
		Step((5 - 1) * 2);
	}

	// ---------------------------------------------------------------------------------------------------------------
	// moves, branches, loads and stores

	void BC1(bool value, bool likely, int16 imm)
	{
		if (!FpuCheckStart()) return;
		if (fpu.csr.compare == value) PipeBranch(mPipePc + BranchOffset(imm));
		else if (likely) PipeSkip();
		else PipeNoBranch();
	}

	void CFC1(int rt, int rd)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		ipu.r[rt] = SExt32(GetControlRegisterFPU(rd));
	}

	void CTC1(int rt, int rd)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		SetControlRegisterFPU(rd, (uint32)ipu.r[rt]);
	}

	void DMFC1(int rt, int fs)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		ipu.r[rt] = GetT64(fs);
	}

	void DMTC1(int rt, int fs)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		SetT64(fs, ipu.r[rt]);
	}

	void MFC1(int rt, int fs)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		ipu.r[rt] = SExt32(GetT32(fs));
	}

	void MTC1(int rt, int fs)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		SetT32(fs, (uint32)ipu.r[rt]);
	}

	void LDC1(int ft, int rs, int16 imm)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		uint64 data;
		if (MemRead(ipu.r[rs] + SImm(imm), 8, out data)) SetT64(ft, data);
	}

	void LWC1(int ft, int rs, int16 imm)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		uint64 data;
		if (MemRead(ipu.r[rs] + SImm(imm), 4, out data)) SetT32(ft, (uint32)data);
	}

	void SDC1(int ft, int rs, int16 imm)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		MemWrite(ipu.r[rs] + SImm(imm), 8, GetT64(ft));
	}

	void SWC1(int ft, int rs, int16 imm)
	{
		if (!scc.status.enable.coprocessor1) { ExcCoprocessor1(); return; }
		MemWrite(ipu.r[rs] + SImm(imm), 4, GetT32(ft));
	}

	void COP1UNIMPLEMENTED()
	{
		if (!FpuCheckStart()) return;
		if (FpeUnimplemented()) { ExcFloatingPoint(); return; }
	}

	// ---------------------------------------------------------------------------------------------------------------
	// COP2 (interpreter-cop2.cpp): only a 64-bit latch

	void MFC2(int rt, int rd)
	{
		if (!scc.status.enable.coprocessor2) { ExcCoprocessor2(); return; }
		ipu.r[rt] = SExt32((uint32)cop2Latch);
	}

	void DMFC2(int rt, int rd)
	{
		if (!scc.status.enable.coprocessor2) { ExcCoprocessor2(); return; }
		ipu.r[rt] = cop2Latch;
	}

	void CFC2(int rt, int rd)
	{
		if (!scc.status.enable.coprocessor2) { ExcCoprocessor2(); return; }
		ipu.r[rt] = SExt32((uint32)cop2Latch);
	}

	void MTC2(int rt, int rd)
	{
		if (!scc.status.enable.coprocessor2) { ExcCoprocessor2(); return; }
		cop2Latch = ipu.r[rt];
	}

	void DMTC2(int rt, int rd)
	{
		if (!scc.status.enable.coprocessor2) { ExcCoprocessor2(); return; }
		cop2Latch = ipu.r[rt];
	}

	void CTC2(int rt, int rd)
	{
		if (!scc.status.enable.coprocessor2) { ExcCoprocessor2(); return; }
		cop2Latch = ipu.r[rt];
	}

	void COP2INVALID()
	{
		if (!scc.status.enable.coprocessor2) { ExcCoprocessor2(); return; }
		ExcReservedInstructionCop2();
	}
}
