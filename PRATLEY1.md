Great question. For tennis, the most reliable way to mark swing start and swing end is to track how quickly the racquet-hand (and racquet, if you can detect it) accelerates toward the ball, then decelerates after contact. Here’s a practical, robust recipe—from simple to pro-grade—so you can implement it today.

Baseline, works well with 1 camera

Goal: Find when the hitter switches from backswing → forward swing (start) and when follow-through settles (end).

1) Get per-frame pose & (optionally) racquet
    •    Pose: shoulder, elbow, wrist, hips (e.g., BlazePose/MoveNet).
    •    Racquet (optional but great): a keypoint for tip or a short line segment from a detector/segmenter. If you can’t get the racquet, the hitting-hand wrist is a good proxy.

2) Build a “swing energy” signal S_t

Compute per-frame:
    •    Wrist speed v_w(t)=\|\Delta \text{wrist}(t)\|/dt
    •    Forearm angular speed \omega_f(t) from elbow–wrist vs. shoulder–elbow segments
    •    (Optional) Racquet-head angular speed \omega_r(t)

Combine and smooth (EMA or Savitzky–Golay):
S_t=\;|v_w(t)|\;+\;\alpha|\omega_f(t)|\;+\;\beta|\omega_r(t)|
Start with \alpha=0.4,\;\beta=0.6; tune later. Normalize features (z-score or divide by each player’s session peak).

3) Detect the forward-swing onset (Start)
    •    Find the last zero-crossing (or sign flip) of horizontal wrist velocity (x-axis toward net) before the main peak of S_t.
That frame = backswing→forward direction reversal → Swing Start.
    •    If zero-crossings are noisy, use a thresholded crossing: the first frame where forward wrist velocity exceeds 20% of session peak and stays >20% for ≥4–6 frames (at 60 fps).

4) Anchor contact (optional but powerful)

If you can detect the ball or use audio:
    •    Ball detection: contact ≈ frame of minimum racquet–ball distance or where ball trajectory kinks / speed jumps.
    •    Audio: spike in waveform/spectrogram ≈ contact.
    •    If you have contact, redefine:
    •    Start = first frame within the prior 250–350 ms where forward angular speed climbs past 15–25% of peak and is increasing.
    •    End = first frame within the next 300–500 ms where S_t falls and stays below 10–15% of peak for ≥8–10 frames.

5) Detect the end of swing (End)

Without contact:
    •    After the global peak of S_t, mark End when all of these hold for ≥8–10 frames:
    •    S_t < 15\% of its peak,
    •    |\omega_f|< small threshold (e.g., 80–120 deg/s),
    •    Hip/shoulder angular acceleration near baseline (player has “finished”).
With contact:
    •    Same as above, but start searching after contact + ~120 ms.

Typical numbers @ 60 fps (guides, not rules)
    •    Forward-swing duration (start → contact): ~180–280 ms.
    •    Peak racquet-head angular speed near contact can exceed 1000–2000 deg/s (FH/serve).
    •    Good thresholds: start 20% of peak; end 10–15% of peak; dwell 6–10 frames.

A simple, reliable heuristic (no ball needed)
    1.    Compute S_t and smooth.
    2.    Find its largest peak in the clip.
    3.    Start = closest earlier frame where forward wrist velocity crosses +20% of its peak and doesn’t drop back immediately.
    4.    End = first frame after the peak where S_t<15\% of peak for ≥10 frames and shoulder angular accel ~0.

If you can see the ball (best-in-class)
    •    Detect ball with a light tracker; predict trajectory.
    •    Contact = min distance ball↔racquet line (or audio spike).
    •    Start = last forward-velocity crossing >20% within 350 ms before contact.
    •    End = S_t <15% for ≥10 frames within 500 ms after contact.
This greatly reduces false starts from take-backs and pump fakes.

Robustness boosters
    •    Camera angle: define the “forward” axis from player orientation (hip→net vector), not raw image x. Estimate using court lines or player facing direction.
    •    Smoothing: EMA with \lambda ≈ 0.3–0.5 or Savitzky–Golay (window 7– nine frames).
    •    Kalman filter on keypoints to cut jitter before differencing.
    •    Two-handed BH / slice: build S_t from the hitting side wrist/forearm; for 2HBH include both wrists with smaller weights.
    •    Practice swings (no ball): you’ll still get start/end from S_t; if you require a ball, gate by “ball present” boolean.
    •    Occlusion: if wrist confidence drops, fall back to elbow or shoulder velocity plus torso rotation rate.

Upgrade paths (if you want “pro”)
    •    Change-point detection on S_t (e.g., CUSUM/ruptures) to auto-find start/end around the big peak.
    •    Template matching with DTW against a canonical swing-energy curve (backswing rise → forward surge → decay).
    •    Sequence models (Temporal CNN/LSTM/Transformer) trained on weak labels (contact frame + ± windows) to output phase labels: prep, backswing, forward, follow-through. Even with 100–200 labeled clips you can beat heuristics.

Pseudocode sketch