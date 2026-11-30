// TMEM uploads: Load_Tile / Load_Block / Load_TLUT. Derived from ParaLLEl-RDP (MIT license,
// Copyright (c) 2020 Themaister): rdp_renderer.cpp (load_tile, load_tile_iteration) and shaders/tmem_update.comp.
// See ../../LICENSE-parallel-rdp.txt.
//
// The GPU version runs one invocation per 16-bit TMEM word and "gathers" which RDRAM word ends up there (this exactly
// models the odd striding / mirroring of mismatching tile and image sizes). Here the same gather runs for all 2048
// words per upload; each upload is applied to TMEM immediately.
using System;

namespace BeefEmu.N64;

extension RdpRenderer
{
	void LoadTileCmd(uint32* w, int32 mode)
	{
		RdpLoadInfo info = default;
		uint32 tile = (w[1] >> 24) & 7;
		info.texAddr = mTexAddr;
		info.texWidth = mTexWidth;
		info.fmt = mTexFmt;
		info.size = mTexSize;
		info.slo = (int32)((w[0] >> 12) & 0xfff);
		info.shi = (int32)((w[1] >> 12) & 0xfff);
		info.tlo = (int32)((w[0] >> 0) & 0xfff);
		info.thi = (int32)((w[1] >> 0) & 0xfff);
		info.mode = mode;
		mLoads++;
		LoadTile((int32)tile, ref info);
	}

	void LoadTile(int32 tile, ref RdpLoadInfo info)
	{
		if (GpuActive)
		{
			if (mGpu.TmemUploadNeedsFlush(info.texAddr))
			{
				mGpu.FlushQueues();
				mGpu.ResolvePending();
			}
			else
				mGpu.ResolveIfLoadTouchesPending(info.texAddr);
		}

		// Detect noop cases.
		if (info.mode != 2)
		{
			if ((info.thi >> 2) < (info.tlo >> 2))
				return;

			uint32 pixelCount = (uint32)(((info.shi >> 2) - (info.slo >> 2)) + 1) & 0xfff;
			if (pixelCount == 0)
				return;
		}
		else
		{
			uint32 pixelCount = (uint32)((info.shi - info.slo) + 1) & 0xfff;
			if (pixelCount == 0 || pixelCount > 2048)
				return;
		}

		if (info.mode == 0)
		{
			let meta = ref mTiles[tile];
			uint32 pixelsCoveredPerLine = (uint32)(((info.shi >> 2) - (info.slo >> 2)) + 1) & 0xfff;

			// Technically, 32-bpp TMEM upload and YUV upload will work like 16bpp, just split into two halves, but that also
			// means we get 2kB wraparound instead of 4kB wraparound, so this works out just fine for our purposes.
			uint32 quadWordsCoveredPerLine = ((pixelsCoveredPerLine << (int32)meta.size) + 15) >> 4;

			// Deal with mismatch in state.
			if (meta.size > info.size)
				quadWordsCoveredPerLine <<= (meta.size - info.size);
			else if (meta.size < info.size)
				quadWordsCoveredPerLine >>= (info.size - meta.size);

			// Compute a conservative estimate for how many bytes we're going to splat down into TMEM.
			uint32 bytesCoveredPerLine = Math.Max(quadWordsCoveredPerLine * 8, meta.stride);

			uint32 maxBytesPerLine = 0x1000;
			// We need to write lower and upper halves at once, so we need to wrap around at 2k boundary.
			if (meta.fmt == 1)
				maxBytesPerLine /= 2;

			uint32 numLines = (uint32)(((info.thi >> 2) - (info.tlo >> 2)) + 1);
			uint32 totalBytesCovered = bytesCoveredPerLine * numLines;

			if (totalBytesCovered > maxBytesPerLine)
			{
				// The content wants to write more than 4k of texture data to TMEM in one go: split up the upload.
				uint32 maxLinesPerIteration = maxBytesPerLine / bytesCoveredPerLine;
				// Align T-state.
				maxLinesPerIteration &= ~1U;

				if (maxLinesPerIteration == 0)
				{
					mUnsupported[UnsupTwoKb]++;
					return;
				}

				for (uint32 line = 0; line < numLines; line += maxLinesPerIteration)
				{
					uint32 toCopyLines = (numLines - line) < maxLinesPerIteration ? (numLines - line) : maxLinesPerIteration;
					RdpLoadInfo tmp = info;
					tmp.tlo = info.tlo + (int32)(line << 2);
					tmp.thi = tmp.tlo + (int32)((toCopyLines - 1) << 2);
					LoadTileIteration(tile, ref tmp, line * meta.stride);
				}

				var size = ref mTiles[tile];
				size.slo = (uint32)info.slo;
				size.shi = (uint32)info.shi;
				size.tlo = (uint32)info.tlo;
				size.thi = (uint32)info.thi;
			}
			else
				LoadTileIteration(tile, ref info, 0);
		}
		else
			LoadTileIteration(tile, ref info, 0);
	}

	void LoadTileIteration(int32 tile, ref RdpLoadInfo info, uint32 tmemOffset)
	{
		var size = ref mTiles[tile];
		var meta = ref mTiles[tile];
		size.slo = (uint32)info.slo;
		size.shi = (uint32)info.shi;
		size.tlo = (uint32)info.tlo;
		size.thi = (uint32)info.thi;

		if (meta.fmt == 1 && ((meta.size != 2) || (info.size != 2)))
		{
			mUnsupported[UnsupYuvSize]++;
			return;
		}

		// This case does not appear to be supported.
		if (info.size == 0)
		{
			mUnsupported[UnsupLoadTile4bpp]++;
			return;
		}

		if (meta.size == 3 && meta.fmt != 0)
		{
			mUnsupported[UnsupTile32NotRgba]++;
			return;
		}

		if (info.mode == 1 && meta.size == 3)
		{
			mUnsupported[UnsupTlut32]++;
			return;
		}

		if (info.mode != 1)
		{
			if ((info.size == 3 && meta.size == 1) || (info.size == 2 && meta.size == 0) || (info.size == 3 && meta.size == 0))
			{
				mUnsupported[UnsupSizeMix]++;
				return;
			}
		}

		RdpUpload upload = default;
		upload.tmemStrideWords = (int32)(meta.stride >> 1);

		uint32 uploadX = 0;
		uint32 uploadY = 0;
		int32 uploadMode = info.mode;

		if (uploadMode == 2)
		{
			uploadX = (uint32)info.slo;
			uploadY = (uint32)info.tlo;

			uint32 pixelCount = (uint32)((info.shi - info.slo + 1) & 0xfff);
			uint32 dt = (uint32)info.thi;

			uint32 maxTmemIteration = (pixelCount - 1) >> (4 - info.size);
			uint32 maxT = (maxTmemIteration * dt) >> 11;

			if (maxT != 0)
			{
				uint32 maxNum64bppElementsBeforeWrap = ((1U << 11) + dt - 1) / dt;
				uint32 minNum64bppElementsBeforeWrap = (1U << 11) / dt;

				bool unevenDt = maxNum64bppElementsBeforeWrap != minNum64bppElementsBeforeWrap;

				if (unevenDt)
				{
					uint32 overflowAmt = dt * maxNum64bppElementsBeforeWrap - (1 << 11);
					overflowAmt *= maxT;
					if (overflowAmt < dt)
					{
						minNum64bppElementsBeforeWrap = maxNum64bppElementsBeforeWrap;
						unevenDt = false;
					}
				}

				upload.dxt = (int32)(dt << 5);

				if (meta.size == 3 || meta.fmt == 1)
				{
					// We iterate twice for Bpp32 and YUV to complete a 64bpp word.
					upload.tmemStrideWords <<= 1;
					if (unevenDt && meta.size != info.size)
					{
						mUnsupported[UnsupBlockInsane]++;
						return;
					}
				}

				// If TMEM and VRAM bpp misalign, we need to fixup this since we step too fast or slow.
				if (meta.size > info.size)
				{
					int32 shamt = meta.size - info.size;
					maxNum64bppElementsBeforeWrap <<= shamt;
					minNum64bppElementsBeforeWrap <<= shamt;
					upload.dxt >>= shamt;
				}
				else if (info.size > meta.size)
				{
					mUnsupported[UnsupLoadBlockVram]++;
					return;
				}

				uint32 maxLineStride64bpp = maxNum64bppElementsBeforeWrap + (uint32)(upload.tmemStrideWords >> 2);
				uint32 minLineStride64bpp = minNum64bppElementsBeforeWrap + (uint32)(upload.tmemStrideWords >> 2);

				upload.minTMod = 1.0f / (float)maxLineStride64bpp;
				upload.maxTMod = 1.0f / (float)minLineStride64bpp;

				upload.width = (int32)pixelCount;
				upload.height = 1;
				upload.tmemStrideWords >>= 2; // Stride in 64bpp instead of 16bpp.
			}
			else
			{
				// We never trigger a case where T is non-zero, so this is equivalent to a Tile upload.
				upload.width = (int32)pixelCount;
				upload.height = 1;
				upload.tmemStrideWords = 0;
				uploadMode = 0;
			}
		}
		else
		{
			uploadX = (uint32)(info.slo >> 2);
			uploadY = (uint32)(info.tlo >> 2);
			upload.width = (int32)((uint32)(((info.shi >> 2) - (info.slo >> 2)) + 1) & 0xfff);
			upload.height = ((info.thi >> 2) - (info.tlo >> 2)) + 1;
		}

		if (upload.width == 0)
			return;

		switch (info.size)
		{
		case 1:
			upload.vramEffectiveWidth = (upload.width + 7) & ~7;
		case 2:
			// In 16-bit VRAM pointer with TLUT, we iterate one texel at a time, not 4.
			if (uploadMode == 1)
				upload.vramEffectiveWidth = upload.width;
			else
				upload.vramEffectiveWidth = (upload.width + 3) & ~3;
		case 3:
			upload.vramEffectiveWidth = (upload.width + 1) & ~1;
		default:
		}

		// Uploads happen in chunks of 8 bytes in groups of 4x16-bits.
		switch (meta.size)
		{
		case 0:
			upload.width = (upload.width + 15) & ~15;
			upload.width >>= 2;
		case 1:
			upload.width = (upload.width + 7) & ~7;
			upload.width >>= 1;
		case 2:
			upload.width = (upload.width + 3) & ~3;
			// Consider YUV uploads to be 32bpp since that's kinda what they are.
			if (meta.fmt == 1)
				upload.width >>= 1;
		case 3:
			upload.width = (upload.width + 1) & ~1;
		default:
		}

		if (upload.height > 1 && uploadMode == 1)
		{
			mUnsupported[UnsupMultilineTlut]++;
			return;
		}

		upload.vramAddr = (int32)(info.texAddr + ((info.texWidth * uploadY + uploadX) << (info.size - 1)));
		upload.vramWidth = uploadMode == 2 ? upload.vramEffectiveWidth : (int32)info.texWidth;
		upload.vramSize = info.size;

		upload.tmemOffset = (int32)((meta.offset + tmemOffset) & 0xfff);
		upload.tmemSize = meta.size;
		upload.tmemFmt = meta.fmt;
		upload.mode = uploadMode;

		upload.invTmemStrideWords = 1.0f / (float)upload.tmemStrideWords;

		// the CPU always applies the upload (TMEM stays on the CPU, the GPU samples snapshots of it)
		if (GpuActive)
		{
			mGpu.BeforeCpuItem();
			mGpu.PrepareUpload();
		}
		UpdateTmem(ref upload);
		if (GpuActive) mGpu.AddUpload(ref upload);
	}

	// ---- tmem_update.comp ----
	void UpdateTmem(ref RdpUpload info)
	{
		for (int32 gid < 2048)
		{
			uint32 cur = mTmem16[gid];
			int32 tmem16Index = gid ^ 1;
			bool upperTmem = tmem16Index >= 0x400;
			bool dirty;

			if (info.mode == 1)
				dirty = UpdateTmemLut(ref info, tmem16Index, ref cur);
			else
			{
				bool yuv = info.tmemFmt == 1;
				if (info.tmemSize == 3 || yuv)
					dirty = UpdateTmem32(ref info, tmem16Index & 0x3ff, upperTmem, yuv, ref cur);
				else
					dirty = UpdateTmem16(ref info, tmem16Index, ref cur);
			}

			if (dirty)
				mTmem16[gid] = (uint16)cur;
		}
	}

	[Inline] static int32 ComputeUploadT(int32 offset, float invStride)
	{
		// This is still exact for all relevant inputs, and much faster than integer divide.
		return (int32)(((float)offset + 0.5f) * invStride);
	}

	// In 32bpp upload mode we read 64 bits and split the result over the lower and upper TMEM.
	bool UpdateTmem32(ref RdpUpload info, int32 tmem16Index, bool upperTmem, bool yuv, ref uint32 outValue)
	{
		int32 tmem16Offset = (info.tmemOffset & 0x7ff) >> 1;
		int32 tmem16Stride = info.tmemStrideWords;

		int32 pixelOffset = (tmem16Index - tmem16Offset) & 0x3ff;
		int32 uploadX, uploadY;
		int32 uploadXXor = 0;

		if (info.mode == 2)
		{
			int32 wordOffset = pixelOffset >> 1;

			if (info.tmemStrideWords == 0)
			{
				int32 iterationCandidateFirst = wordOffset & ~1;
				int32 iterationCandidateSecond = iterationCandidateFirst + 1;
				int32 firstT = (iterationCandidateFirst * info.dxt) >> 16;
				int32 secondT = (iterationCandidateSecond * info.dxt) >> 16;
				if (firstT != secondT)
				{
					int32 firstWriteIndex = iterationCandidateFirst ^ (firstT & 1);
					int32 secondWriteIndex = iterationCandidateSecond ^ (secondT & 1);
					if (secondWriteIndex == wordOffset)
						uploadXXor = (secondT & 1) << 1;
					else if (firstWriteIndex == wordOffset)
						uploadXXor = (firstT & 1) << 1;
					else
						return false;
				}
				else
					uploadXXor ^= (firstT & 1) << 1;
			}
			else
			{
				int32 minT = ComputeUploadT(wordOffset & ~1, info.minTMod);
				int32 maxT = ComputeUploadT(wordOffset | 1, info.maxTMod);

				int32 maxWordCandidate = (wordOffset | 1) - tmem16Stride * minT;
				int32 minWordCandidate = (wordOffset & ~1) - tmem16Stride * maxT;

				minT = RdpC.Max(minT, (minWordCandidate * info.dxt) >> 16);
				maxT = RdpC.Min(maxT, (maxWordCandidate * info.dxt) >> 16);

				bool foundCandidate = false;
				for (int32 t = maxT; t >= minT; t--)
				{
					int32 candidateSolutionFirst = (wordOffset & ~1) - tmem16Stride * t;
					int32 candidateSolutionSecond = (wordOffset | 1) - tmem16Stride * t;

					int32 candidateTFirst = (candidateSolutionFirst * info.dxt) >> 16;
					int32 candidateTSecond = (candidateSolutionSecond * info.dxt) >> 16;

					if (((candidateSolutionSecond + candidateTSecond * tmem16Stride) ^ (candidateTSecond & 1)) == wordOffset)
					{
						foundCandidate = true;
						pixelOffset = (candidateSolutionSecond << 1) + (pixelOffset & 1);
						break;
					}
					else if (((candidateSolutionFirst + candidateTFirst * tmem16Stride) ^ (candidateTFirst & 1)) == wordOffset)
					{
						foundCandidate = true;
						pixelOffset = (candidateSolutionFirst << 1) + (pixelOffset & 1);
						break;
					}
				}

				// We strided over this 64bpp word.
				if (!foundCandidate)
					return false;
			}

			uploadX = pixelOffset;
			uploadY = 0;
		}
		else if (tmem16Stride == 0)
		{
			uploadX = pixelOffset;
			uploadY = info.height - 1;
		}
		else
		{
			uploadY = ComputeUploadT(pixelOffset, info.invTmemStrideWords);
			uploadX = pixelOffset - uploadY * tmem16Stride;

			// If stride is smaller than width, we'll need to unroll the last line.
			if (uploadY >= info.height)
			{
				uploadX += tmem16Stride * (uploadY - info.height + 1);
				uploadY = info.height - 1;
			}
		}

		int32 lastLineUploadX = uploadX ^ ((uploadY & 1) << 1);
		if (lastLineUploadX >= info.width && uploadY > 0)
		{
			// If the last line won't trigger a write, the previous line probably did.
			uploadY--;
			uploadX += tmem16Stride;
		}

		int32 iterationOffset = 0;

		uploadX ^= ((uploadY & 1) << 1) | uploadXXor;

		if (info.vramSize == 3 || yuv)
		{
			iterationOffset = 4 * (uploadX & ~1);
		}
		else if (info.vramSize == 2)
		{
			if ((uploadX & 2) != 0)
			{
				// We're not writing in this line, but the previous line might have!
				if (uploadY > 0)
				{
					uploadY--;
					uploadX += tmem16Stride;
					uploadX ^= 2;
				}
				else
				{
					// These 2 words will never be written to.
					return false;
				}
			}
			iterationOffset = 2 * (uploadX & ~1);
		}
		else if (info.vramSize == 1)
		{
			// 4 potential mirrors.
			for (int32 i = 0; i < 4 && uploadY > 0 && (uploadX & 6) != 0; i++)
			{
				uploadY--;
				uploadX += tmem16Stride;
				uploadX ^= 2;
			}

			if ((uploadX & 6) != 0)
			{
				// These 6 words will never be written to.
				return false;
			}

			iterationOffset = uploadX & ~1;
		}

		if (uploadX >= info.width)
			return false;

		int32 lineRdramAddr = info.vramAddr + ((uploadY * info.vramWidth) << (info.vramSize - 1));

		// The loading pipeline reads 64 bits per iteration.
		int32 rdramAddr = lineRdramAddr + iterationOffset + 4 * (uploadX & 1);

		uint32 word;
		if ((rdramAddr & 3) == 0)
			word = Vram32((uint32)rdramAddr >> 2);
		else
		{
			word = (Vram8((uint32)rdramAddr) << 24) | (Vram8((uint32)(rdramAddr + 1)) << 16) |
				(Vram8((uint32)(rdramAddr + 2)) << 8) | Vram8((uint32)(rdramAddr + 3));
		}

		if (yuv)
		{
			// Lower TMEM receives interleaved UV samples, while upper receives Y.
			if (upperTmem)
			{
				uint32 y0 = (word >> 16) & 0xff;
				uint32 y1 = (word >> 0) & 0xff;
				word = (y0 << 8) | y1;
			}
			else
			{
				uint32 u = (word >> 24) & 0xff;
				uint32 v = (word >> 8) & 0xff;
				word = (u << 8) | v;
			}
		}
		else
		{
			word >>= 16 - 16 * (upperTmem ? 1 : 0);
			word &= 0xffff;
		}
		outValue = word;
		return true;
	}

	bool UpdateTmem16(ref RdpUpload info, int32 tmem16Index, ref uint32 outValue)
	{
		int32 tmem16Offset = (info.tmemOffset & 0xfff) >> 1;
		int32 tmem16Stride = info.tmemStrideWords;

		int32 pixelOffset = (tmem16Index - tmem16Offset) & 0x7ff;
		int32 uploadX, uploadY;
		int32 uploadXXor = 0;

		if (info.mode == 2)
		{
			int32 wordOffset = pixelOffset >> 2;

			if (info.tmemStrideWords == 0)
			{
				uploadXXor = (((wordOffset * info.dxt) >> 16) & 1) << 1;
			}
			else
			{
				int32 minT = ComputeUploadT(wordOffset, info.minTMod);
				int32 maxT = ComputeUploadT(wordOffset, info.maxTMod);

				int32 maxWordCandidate = wordOffset - tmem16Stride * minT;
				int32 minWordCandidate = wordOffset - tmem16Stride * maxT;

				minT = RdpC.Max(minT, (minWordCandidate * info.dxt) >> 16);
				maxT = RdpC.Min(maxT, (maxWordCandidate * info.dxt) >> 16);

				bool foundCandidate = false;
				for (int32 t = maxT; t >= minT; t--)
				{
					int32 candidateSolution = wordOffset - tmem16Stride * t;
					int32 computedT = (candidateSolution * info.dxt) >> 16;
					if (candidateSolution + computedT * tmem16Stride == wordOffset)
					{
						foundCandidate = true;
						uploadXXor = (computedT & 1) << 1;
						pixelOffset = (candidateSolution << 2) + (pixelOffset & 3);
					}
				}

				// We strided over this 64bpp word.
				if (!foundCandidate)
					return false;
			}

			uploadX = pixelOffset;
			uploadY = 0;
		}
		else if (tmem16Stride == 0)
		{
			uploadX = pixelOffset;
			uploadY = info.height - 1;
		}
		else
		{
			uploadY = ComputeUploadT(pixelOffset, info.invTmemStrideWords);
			uploadX = pixelOffset - uploadY * tmem16Stride;

			// If stride is smaller than width, we'll need to unroll the last line.
			if (uploadY >= info.height)
			{
				uploadX += tmem16Stride * (uploadY - info.height + 1);
				uploadY = info.height - 1;
			}
		}

		int32 iterationOffset = 0;
		if (info.tmemSize != info.vramSize)
		{
			if (info.vramSize - info.tmemSize == 1)
			{
				// If TMEM is N bpp but VRAM is 2N bpp, we will get mirrored writes here.
				iterationOffset = (uploadX & ~3) * 4;
				if ((uploadX & ~3) + 2 < (info.vramEffectiveWidth >> (3 - info.vramSize)))
					iterationOffset += 8;
			}
			else if (info.tmemSize == 2 && info.vramSize == 1)
			{
				if ((uploadX & 4) != 0)
				{
					if ((tmem16Stride & 4) != 0 && uploadY > 0)
					{
						uploadY--;
						uploadX += tmem16Stride;
					}
					else
					{
						// These 4 words will never be written to.
						return false;
					}
				}
				iterationOffset = uploadX & ~3;
			}
		}
		else
		{
			// Normal case TMEM size aligns with VRAM size.
			iterationOffset = (uploadX & ~3) * 2;
		}

		if (uploadX >= info.width)
			return false;

		int32 lineRdramAddr = info.vramAddr + ((uploadY * info.vramWidth) << (info.vramSize - 1));
		uploadX ^= ((uploadY & 1) << 1) | uploadXXor;

		// The loading pipeline reads 64 bits per iteration.
		int32 rdramAddr = lineRdramAddr + iterationOffset + 2 * (uploadX & 3);

		uint32 word;
		if ((rdramAddr & 1) == 0)
			word = Vram16((uint32)rdramAddr >> 1);
		else
			word = (Vram8((uint32)rdramAddr) << 8) | Vram8((uint32)(rdramAddr + 1));

		outValue = word;
		return true;
	}

	bool UpdateTmemLut(ref RdpUpload info, int32 tmem16Index, ref uint32 outValue)
	{
		int32 tmem16Offset = (info.tmemOffset & 0xfff) >> 1;
		int32 pixelOffset = (tmem16Index - tmem16Offset) & 0x7ff;
		int32 pixelOffsetSplat;

		if (info.vramSize - info.tmemSize == 2)
		{
			pixelOffsetSplat = pixelOffset >> 2;
			pixelOffsetSplat <<= info.vramSize - 2;
			if (pixelOffsetSplat >= info.vramEffectiveWidth)
				return false;
		}
		else if (info.vramSize - info.tmemSize == 1)
		{
			if ((pixelOffset & 4) == 0)
			{
				int32 shamt = info.tmemSize + (info.vramSize == 2 ? 2 : 0);
				pixelOffsetSplat = (pixelOffset & ~7) >> shamt;
				if (pixelOffsetSplat >= info.vramEffectiveWidth)
					return false;
			}
			else
				return false;
		}
		else if (info.vramSize == info.tmemSize)
		{
			if ((pixelOffset & 0xc) == 0)
			{
				int32 shamt = info.tmemSize + (info.vramSize == 2 ? 2 : 0);
				pixelOffsetSplat = (pixelOffset & ~3) >> shamt;
				if (pixelOffsetSplat >= info.vramEffectiveWidth)
					return false;
			}
			else
				return false;
		}
		else if (info.vramSize - info.tmemSize == -1)
		{
			if ((pixelOffset & 0x1c) == 0)
			{
				int32 shamt = info.tmemSize;
				pixelOffsetSplat = (pixelOffset >> shamt) & ~7;
				if (pixelOffsetSplat >= info.vramEffectiveWidth)
					return false;
			}
			else
				return false;
		}
		else
		{
			// 4bpp tile, 32bpp VRAM. Mirrored writes.
			int32 spanIteration = pixelOffset >> 2;
			spanIteration = spanIteration * 2;
			int32 spanPixel = spanIteration * 2;
			if (spanPixel + 2 < info.vramEffectiveWidth)
				spanPixel += 2;

			if (spanPixel >= info.vramEffectiveWidth)
				return false;

			pixelOffsetSplat = spanPixel;
		}

		int32 rdramAddr = info.vramAddr + (pixelOffsetSplat << (info.vramSize - 1));

		// Odd behavior when we have unaligned TLUT uploads.
		rdramAddr += 2 * (rdramAddr & 1) * (pixelOffset & 3);

		uint32 word;
		if ((rdramAddr & 1) == 0)
			word = Vram16((uint32)rdramAddr >> 1);
		else
			word = (Vram8((uint32)rdramAddr) << 8) | Vram8((uint32)(rdramAddr + 1));

		outValue = word;
		return true;
	}
}
