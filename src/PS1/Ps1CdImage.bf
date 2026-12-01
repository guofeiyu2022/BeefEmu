// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
using System;
using System.IO;
using System.Collections;

namespace BeefEmu.PS1;

// Virtual compact disc. ares keeps a normalised 2448-byte-per-sector image (2352 data + 96 subchannel, including the lead-in)
// that mia builds from the cue sheet. Here the same image is produced lazily, one sector at a time, straight from the
// .bin/.wav files so that a multi-file 700 MB disc needs no memory. Sector n (LBA) lives at ABA = LBA + 150.

static class CdBcd
{
	public static uint8 Encode(int v) => (uint8)(((v / 10) << 4) | (v % 10));
	public static int Decode(uint32 b) => (int)((b >> 4) * 10 + (b & 15));
	public static bool Valid(uint32 b) => (b & 15) < 10 && (b >> 4) < 10;
}

struct CdMsf
{
	public uint8 minute, second, frame;
	public bool valid;

	public static CdMsf FromABA(int32 aba)
	{
		int32 frames = aba;
		CdMsf r = default;
		if (frames < 0) frames = 100 * 60 * 75 + frames;
		if (frames < 0 || frames >= 100 * 60 * 75) return r;
		r.minute = (uint8)(frames / (60 * 75) % 100);
		r.second = (uint8)(frames / 75 % 60);
		r.frame = (uint8)(frames % 75);
		r.valid = true;
		return r;
	}

	public static CdMsf FromLBA(int32 lba) => FromABA(lba + 150);

	public static int32 ToLBA(int minute, int second, int frame)
	{
		int32 frames = (int32)(minute * 60 * 75 + second * 75 + frame);
		if (minute >= 90 && minute <= 99) frames -= 100 * 60 * 75;
		return frames - 150;
	}
}

struct CdTrack
{
	public uint8 control;
	public int32[100] lba;
	public int32[100] end;
	public bool[100] has;
	public int firstIndex, lastIndex;

	public bool Valid => has[1];
	public bool IsData => (control & 0b1100) == 0b0100;

	public bool InRange(int32 l)
	{
		if (firstIndex < 0 || lastIndex < 0) return false;
		return l >= lba[firstIndex] && l <= end[lastIndex];
	}

	public int InIndex(int32 l)
	{
		for (int i < 100)
			if (has[i] && l >= lba[i] && l <= end[i]) return i;
		return -1;
	}
}

class CdSession
{
	public const int32 LeadOutSectors = 6750;
	public CdTrack[100] tracks;
	public int32 leadOutLba;
	public int firstTrack = 0xff, lastTrack = 0xff;

	public bool Track(int id, out CdTrack* t)
	{
		t = null;
		if (id < 1 || id >= 100 || !tracks[id].Valid) return false;
		t = &tracks[id];
		return true;
	}

	public int InTrack(int32 l)
	{
		for (int id = 1; id < 100; id++)
			if (tracks[id].Valid && tracks[id].InRange(l)) return id;
		return 0;
	}

	// calculates the index end sectors (Session::synchronize)
	public void Synchronize()
	{
		int32 end = leadOutLba - 1;
		for (int t = 99; t >= 0; t--)
		{
			var track = ref tracks[t];
			if (!HasAny(track)) continue;
			for (int i = 99; i >= 0; i--)
			{
				if (!track.has[i]) continue;
				track.end[i] = end;
				end = track.lba[i] - 1;
			}
			track.firstIndex = -1;
			track.lastIndex = -1;
			for (int i < 100) if (track.has[i]) { track.firstIndex = i; break; }
			for (int i = 99; i >= 0; i--) if (track.has[i]) { track.lastIndex = i; break; }
		}
		firstTrack = 0xff;
		lastTrack = 0xff;
		for (int t = 1; t < 100; t++)
		{
			if (!tracks[t].Valid) continue;
			if (firstTrack > 99) firstTrack = t;
			lastTrack = t;
		}
	}

	static bool HasAny(CdTrack track)
	{
		for (int i < 100) if (track.has[i]) return true;
		return false;
	}
}

class CdImage
{
	struct Segment
	{
		public int file;
		public int64 fileSector; // first sector inside the file
		public int32 count;
		public int32 lbaStart;
	}

	class CdFile
	{
		public FileStream stream = new .() ~ delete _;
		public int sectorSize;
		public int64 skip;
		public bool wave;
	}

	public CdSession session = new .() ~ delete _;
	List<CdFile> mFiles = new .() ~ DeleteContainerAndItems!(_);
	List<Segment> mSegments = new .() ~ delete _;
	public String mTitle = new .() ~ delete _;
	public String mRegion = new .() ~ delete _;
	public bool mAudio;

	class CueTrack
	{
		public int number;
		public String type = new .() ~ delete _;
		public List<(int number, int lba)> indices = new .() ~ delete _;
		public int pregap = -1;
	}

	class CueFile
	{
		public String name = new .() ~ delete _;
		public String type = new .() ~ delete _;
		public List<CueTrack> tracks = new .() ~ DeleteContainerAndItems!(_);
	}

	static int ParseMsf(StringView s)
	{
		int[3] parts = default;
		int n = 0;
		for (let p in s.Split(':'))
		{
			if (n >= 3) break;
			parts[n++] = int.Parse(p).GetValueOrDefault();
		}
		return parts[0] * 4500 + parts[1] * 75 + parts[2];
	}

	public bool Load(StringView cuePath, String error)
	{
		var text = scope String();
		if (File.ReadAllText(cuePath, text) case .Err)
		{
			error.Append("cannot read cue sheet");
			return false;
		}
		text.Replace("\r", "");

		var files = scope List<CueFile>();
		defer { for (let f in files) delete f; }
		CueFile cf = null;
		CueTrack ct = null;
		for (var lineIn in text.Split('\n'))
		{
			StringView line = lineIn;
			line.Trim();
			if (line.IsEmpty) continue;
			String upper = scope String(line);
			upper.ToUpper();
			if (upper.StartsWith("FILE "))
			{
				cf = new CueFile();
				files.Add(cf);
				ct = null;
				int q1 = line.IndexOf('"');
				int q2 = line.LastIndexOf('"');
				if (q1 >= 0 && q2 > q1) cf.name.Append(line.Substring(q1 + 1, q2 - q1 - 1));
				else
				{
					StringView rest = line.Substring(5);
					rest.Trim();
					int sp = rest.LastIndexOf(' ');
					cf.name.Append(sp > 0 ? rest.Substring(0, sp) : rest);
				}
				int lsp = line.LastIndexOf(' ');
				cf.type.Append(line.Substring(lsp + 1));
				cf.type.ToLower();
			}
			else if (upper.StartsWith("TRACK ") && cf != null)
			{
				ct = new CueTrack();
				cf.tracks.Add(ct);
				StringView rest = line.Substring(6);
				rest.Trim();
				int sp = rest.IndexOf(' ');
				ct.number = int.Parse(sp > 0 ? rest.Substring(0, sp) : rest).GetValueOrDefault();
				if (sp > 0)
				{
					StringView ty = rest.Substring(sp + 1);
					ty.Trim();
					ct.type.Append(ty);
					ct.type.ToLower();
				}
			}
			else if (upper.StartsWith("INDEX ") && ct != null)
			{
				StringView rest = line.Substring(6);
				rest.Trim();
				int sp = rest.IndexOf(' ');
				if (sp > 0)
				{
					int num = int.Parse(rest.Substring(0, sp)).GetValueOrDefault();
					StringView ms = rest.Substring(sp + 1);
					ms.Trim();
					if (num >= 0 && num < 100) ct.indices.Add((num, ParseMsf(ms)));
				}
			}
			else if (upper.StartsWith("PREGAP ") && ct != null)
			{
				StringView ms = line.Substring(7);
				ms.Trim();
				ct.pregap = ParseMsf(ms);
			}
		}
		if (files.IsEmpty || files[0].tracks.IsEmpty) { error.Append("empty cue sheet"); return false; }

		var dir = scope String();
		Path.GetDirectoryPath(cuePath, dir);

		int32 fileBase = 0;
		var s = session;
		for (let file in files)
		{
			if (file.tracks.IsEmpty) continue;
			let cdf = new CdFile();
			mFiles.Add(cdf);
			let fileIdx = mFiles.Count - 1;
			var full = scope String();
			Path.InternalCombine(full, dir, file.name);
			if (cdf.stream.Open(full, .Read, .Read) case .Err)
			{
				error.AppendF("cannot open {}", full);
				return false;
			}
			cdf.wave = file.type == "wave";
			cdf.skip = cdf.wave ? 44 : 0;
			let ty = file.tracks[0].type;
			cdf.sectorSize = (ty == "mode1/2048") ? 2048 : 2352;
			int64 fileSectors = (cdf.stream.Length - cdf.skip) / cdf.sectorSize;

			// first sector of every track (file relative)
			Segment seg = .() { file = fileIdx, fileSector = 0, count = 0, lbaStart = fileBase };
			for (let track in file.tracks)
			{
				if (track.number < 1 || track.number > 99 || track.indices.IsEmpty) continue;
				var tr = ref s.tracks[track.number];
				tr.control = track.type == "audio" ? 0b0000 : 0b0100;
				int first = int.MaxValue;
				for (let ix in track.indices) if (ix.lba < first) first = ix.lba;
				if (track.pregap > 0)
				{
					// silent gap inserted before the track (not stored in the file)
					seg.count = (int32)(first - seg.fileSector);
					if (seg.count > 0) mSegments.Add(seg);
					tr.has[0] = true;
					tr.lba[0] = fileBase + (int32)first;
					tr.end[0] = tr.lba[0] + (int32)track.pregap - 1;
					fileBase += (int32)track.pregap;
					seg = .() { file = fileIdx, fileSector = first, count = 0, lbaStart = fileBase + (int32)first };
				}
				for (let ix in track.indices)
				{
					if (ix.number == 0 && track.pregap > 0) continue;
					tr.has[ix.number] = true;
					tr.lba[ix.number] = fileBase + (int32)ix.lba;
				}
			}
			seg.count = (int32)(fileSectors - seg.fileSector);
			if (seg.count > 0) mSegments.Add(seg);
			fileBase += (int32)fileSectors;
		}
		s.leadOutLba = fileBase;
		// nall Session::decode: track 1 always owns the 150-sector pregap before its index 1 (LBA -150..-1)
		if (s.tracks[1].has[1] && !s.tracks[1].has[0])
		{
			s.tracks[1].has[0] = true;
			s.tracks[1].lba[0] = s.tracks[1].lba[1] - 150;
		}
		s.Synchronize();
		if (s.firstTrack > 99) { error.Append("no tracks"); return false; }

		mAudio = !s.tracks[s.firstTrack].IsData;
		AnalyzeRegion();
		return true;
	}

	void AnalyzeRegion()
	{
		mRegion.Set("NTSC-U, PAL");
		if (mAudio) return;
		uint8[2448] raw = default;
		FillSector(4, &raw[0]);
		var t = scope String();
		for (int i < 2048) t.Append((char8)raw[24 + i]);
		if (t.Contains("Sony Computer Entertainment Inc.")) mRegion.Set("NTSC-J");
		if (t.Contains("Sony Computer Entertainment Amer")) mRegion.Set("NTSC-U");
		if (t.Contains("Sony Computer Entertainment of America")) mRegion.Set("NTSC-U");
		if (t.Contains("Sony Computer Entertainment Euro")) mRegion.Set("PAL");
	}

	static uint16 Crc16(uint8* data, int len)
	{
		uint16 crc = 0;
		for (int i < len)
		{
			crc ^= (uint16)((uint32)data[i] << 8);
			for (int b < 8) crc = (uint16)((crc << 1) ^ ((crc & 0x8000) != 0 ? 0x1021 : 0));
		}
		return ~crc;
	}

	// Subchannel Q for a sector (as CD::Session::encode builds it). Returns false when the position has none.
	public bool GetQ(int32 lba, uint8* q)
	{
		let s = session;
		bool leadOut = lba >= s.leadOutLba && lba < s.leadOutLba + CdSession.LeadOutSectors;
		if (leadOut)
		{
			q[0] = 0x01; q[1] = 0xaa; q[2] = 0x01;
			var msf = CdMsf.FromABA(lba - s.leadOutLba);
			q[3] = CdBcd.Encode(msf.minute); q[4] = CdBcd.Encode(msf.second); q[5] = CdBcd.Encode(msf.frame);
			q[6] = 0;
			msf = CdMsf.FromLBA(lba);
			q[7] = CdBcd.Encode(msf.minute); q[8] = CdBcd.Encode(msf.second); q[9] = CdBcd.Encode(msf.frame);
		}
		else
		{
			int tid = 0, iid = -1;
			for (int t = 1; t < 100 && tid == 0; t++)
			{
				if (!s.tracks[t].Valid) continue;
				int ix = s.tracks[t].InIndex(lba);
				if (ix >= 0) { tid = t; iid = ix; }
			}
			if (tid == 0) return false;
			let tr = ref s.tracks[tid];
			q[0] = (uint8)(tr.control << 4 | 1);
			q[1] = CdBcd.Encode(tid);
			q[2] = CdBcd.Encode(iid);
			int32 rel;
			if (iid == 0 && tr.has[1]) { rel = tr.lba[1] - lba; if (rel < 0) rel = 0; }
			else { rel = lba - tr.lba[1]; if (rel < 0) rel = 0; }
			var msf = CdMsf.FromABA(rel);
			q[3] = CdBcd.Encode(msf.minute); q[4] = CdBcd.Encode(msf.second); q[5] = CdBcd.Encode(msf.frame);
			q[6] = 0;
			msf = CdMsf.FromLBA(lba);
			q[7] = CdBcd.Encode(msf.minute); q[8] = CdBcd.Encode(msf.second); q[9] = CdBcd.Encode(msf.frame);
		}
		uint16 crc = Crc16(q, 10);
		q[10] = (uint8)(crc >> 8);
		q[11] = (uint8)crc;
		return true;
	}

	// Fills 2448 bytes (2352 sector + 96 subchannel) for the sector at the given LBA.
	public void FillSector(int32 lba, uint8* output)
	{
		Internal.MemSet(output, 0, 2448);
		for (let seg in mSegments)
		{
			if (lba < seg.lbaStart || lba >= seg.lbaStart + seg.count) continue;
			let f = mFiles[seg.file];
			int64 sector = seg.fileSector + (lba - seg.lbaStart);
			f.stream.Seek(f.skip + sector * f.sectorSize);
			if (f.sectorSize == 2352)
				f.stream.TryRead(Span<uint8>(output, 2352));
			else
			{
				output[1] = 0xff; output[2] = 0xff; output[3] = 0xff; output[4] = 0xff; output[5] = 0xff;
				output[6] = 0xff; output[7] = 0xff; output[8] = 0xff; output[9] = 0xff; output[10] = 0xff;
				var msf = CdMsf.FromLBA(lba);
				output[12] = CdBcd.Encode(msf.minute);
				output[13] = CdBcd.Encode(msf.second);
				output[14] = CdBcd.Encode(msf.frame);
				output[15] = 0x01;
				f.stream.TryRead(Span<uint8>(output + 16, 2048));
			}
			break;
		}
		uint8[12] q = default;
		if (GetQ(lba, &q[0]))
			for (int i < 12) output[2352 + 12 + i] = q[i];
	}
}
