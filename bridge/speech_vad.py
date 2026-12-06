"""Trailing-only ASR trimming. No endpoint decisions or audio persistence."""
import numpy as np


def trim_trailing(samples, speech_end=None, rate=16000):
    frame = rate // 50
    blocks = len(samples) // frame
    if blocks < 20:
        return samples
    windows = samples[:blocks * frame].reshape(blocks, frame)
    rms = np.sqrt(np.mean(windows * windows, axis=1))
    if speech_end is None:
        voiced = np.flatnonzero(rms >= max(0.018, float(np.percentile(rms, 15)) * 3.2))
        if voiced.size < 3:
            return samples
        speech_end = (int(voiced[-1]) + 1) * frame
    if not 0 < speech_end <= len(samples):
        return samples
    # Also retain quiet late speech detected by the lower energy threshold.
    end = min(len(samples), speech_end + rate // 4)
    if len(samples) - end < rate // 10 or np.any(rms[end // frame:] > 0.008):
        return samples
    if np.any(np.abs(samples[blocks * frame:]) > 0.008):
        return samples
    return samples[:end]
