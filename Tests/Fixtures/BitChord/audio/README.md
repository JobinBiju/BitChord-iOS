`fragmented-aac.m4a` contains two seconds of generated silence, not downloaded music.
It reproduces an AVFoundation duration issue seen with YouTube fragmented AAC:
empty initialization tracks declare a full duration, which is added to the fragments.

Generated with FFmpeg's `anullsrc=r=44100:cl=stereo`, `-t 2 -c:a aac -b:a 96k
-movflags +frag_keyframe+empty_moov+default_base_moof -frag_duration 500000 -f mp4`.
The version-zero `mvhd`, `tkhd`, and `mdhd` durations were then set to two seconds
in their respective timescales. The regression checks normalize these fields and
ask AVFoundation for the actual duration, as well as checking range delivery and
rejecting malformed, progressive, or nonempty initialization tracks.
