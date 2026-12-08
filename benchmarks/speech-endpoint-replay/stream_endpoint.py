"""Causal 20-ms microphone endpoint and limited playback-reference canceller for Windows replay."""
from collections import deque

import numpy as np
import webrtcvad

RATE = 16000
FRAME = 320
STEP = 20


class ReferenceCanceller:
    """Estimate up to two echo paths from playback samples already emitted by the app."""
    def __init__(self):
        self.delay_limit = 1600  # 100 ms
        self.history = np.zeros(self.delay_limit, dtype=np.float32)
        self.delay = 0
        self.gain = 0.0
        self.delay2 = 0
        self.gain2 = 0.0

    def process(self, mic, playback):
        ref = np.concatenate((self.history, playback))
        self.history = ref[-self.delay_limit:].copy()
        if np.max(np.abs(ref)) < 0.0005:
            return mic
        sums = np.r_[0.0,np.cumsum(np.square(ref),dtype=np.float64)]
        energies = (sums[FRAME:] - sums[:-FRAME]).clip(0.0)
        dots = np.correlate(ref,mic,"valid")
        denom = np.sqrt(np.maximum(energies*np.dot(mic,mic),1e-14))
        scores = np.where(energies > 0.0001, dots/denom, 0.0)
        index = int(np.argmax(scores))
        if scores[index] >= 0.78:
            self.delay = self.delay_limit-index
            self.gain = float(np.clip(dots[index]/energies[index],0,1.2))
            primary = ref[index:index+FRAME]
            residual = mic - self.gain*primary
            residual_energy = float(residual @ residual)
            if residual_energy > 0.014*float(mic @ mic):
                second = np.correlate(ref,residual,"valid")
                confidence = np.abs(second)/np.sqrt(np.maximum(energies*residual_energy,1e-14))
                confidence[np.maximum(0,index-8):min(len(scores),index+9)] = 0
                j = int(confidence.argmax())
                if energies[j]>0.0001 and confidence[j]>0.75:
                    reflection = ref[j:j+FRAME]
                    cross = float(primary @ reflection)
                    A = np.array([[energies[index]+1e-6,cross],[cross,energies[j]+1e-6]])
                    gains = np.linalg.solve(A,[dots[index],dots[j]])
                    self.gain = float(np.clip(gains[0],0,1.2))
                    self.delay2 = self.delay_limit-j
                    self.gain2 = float(np.clip(gains[1],-0.8,0.8))
            elif scores[index] > 0.98:
                self.gain2 = 0.0
        k = self.delay_limit-self.delay
        j = self.delay_limit-self.delay2
        return mic - self.gain*ref[k:k+FRAME] - self.gain2*ref[j:j+FRAME]


class Endpoint:
    """Waveform-only endpoint. Preview readiness never dispatches a camera command."""
    def __init__(self, policy, cancel=True):
        if policy not in {"180","600","800","two_stage","raw_600"}:
            raise ValueError("Unknown endpoint policy")
        self.policy = policy
        self.vad = webrtcvad.Vad(2)
        self.echo = ReferenceCanceller() if cancel else None
        self.started = False
        self.positives = deque(maxlen=3)
        self.ms = 0
        self.onset = 0
        self.last_voice = 0
        self.observed_pause = False
        self.provisional = False
        self.window = np.hanning(FRAME).astype(np.float32)

    def feed(self, mic, playback):
        if mic.shape != (FRAME,) or playback.shape != (FRAME,):
            raise ValueError("Expect exactly one pair of 20-ms frames")
        if self.echo is not None:
            mic = self.echo.process(mic, playback)
        pcm = np.rint(np.clip(mic,-1,1)*32767).astype("<i2").tobytes()
        voiced = self.vad.is_speech(pcm,RATE)
        if voiced and self.policy != "raw_600":
            # Require structured acoustic evidence at onset. WebRTC can mark stationary noise
            # as speech during cold start. Keep its own hangover once the turn has begun.
            if not self.started:
                spectrum = np.abs(np.fft.rfft(mic*self.window))[3:141]**2 + 1e-12
                flatness = np.exp(np.log(spectrum).mean())/spectrum.mean()
                voiced = flatness < 0.38
        self.ms += STEP
        self.positives.append(voiced)
        events = []
        if self.started and self.ms-self.onset >= 18000:
            self.started = False
            self.positives.clear()
            self.observed_pause = self.provisional = False
            return [("timeout",self.ms)]
        if not self.started:
            if len(self.positives) == 3 and sum(self.positives) >= 2:
                self.started = True
                self.onset = self.ms - 2*STEP
                self.last_voice = self.ms
                events.append(("speech",self.ms))
            return events

        if voiced:
            if self.ms - self.last_voice >= 200:
                self.observed_pause = True
            if self.provisional:
                self.provisional = False
                events.append(("resumed",self.ms))
            self.last_voice = self.ms
            return events

        silence = self.ms-self.last_voice
        if self.policy == "two_stage":
            if silence >= 180 and not self.provisional:
                self.provisional = True
                events.append(("provisional",self.ms))
            # A short first phrase or audible pause followed by a restart gets additional time.
            hang = 900 if self.last_voice-self.onset < 1100 or self.observed_pause else 520
        else:
            hang = 600 if self.policy == "raw_600" else int(self.policy)
        if silence >= hang:
            events.append(("commit",self.ms))
            self.started = False
            self.positives.clear()
            self.observed_pause = self.provisional = False
        return events

