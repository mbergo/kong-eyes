# Logo prompt for kong-eyes

Paste the prompt below into Gemini (image generation). Pick one of the four variations, then use
the follow-up prompts to get the versions the dashboard needs.

The colours are the ones the dashboard already uses (`--kong`, `--ink`, `--warn`).

## Main prompt

```
Design an app icon and logo mark for "kong-eyes", a tool that watches the safety
guardrails on an AI gateway and shows, for every prompt, which guardrail stopped it,
which let it through, and which got it wrong.

Concept: a single eye, seen straight on, built from simple geometric shapes. The outer
shape of the eye is formed by two or three thin vertical bars or gates standing in a
row, like checkpoints a request passes through, with the eye's almond outline cut
across them. The iris is a clean circle; the pupil is a small solid dot placed slightly
off-centre, as if it has just noticed something. One of the bars may be broken or
shorter than the others, to suggest a guardrail that failed. The mark must read as an
eye first and as a row of gates second.

Do not draw: a gorilla, an ape, a monkey, a face, eyelashes, a camera, a shield, a
padlock, a robot, a brain, a circuit pattern, a magnifying glass, or a surveillance
camera. It should feel calm and precise, not menacing.

Style: flat, geometric, minimal vector logo. Uniform stroke weight, slightly rounded
ends, clear symmetry except for the off-centre pupil. No gradients, no 3D, no bevels,
no drop shadows, no glow, no texture.

Colours: exactly two, plus one optional accent. Mark in teal #4fc9bb on a warm
near-black background #1d1b1a. Optionally, the pupil or the broken bar alone in
orange #ff8d68. High contrast. It must still read clearly at 16x16 pixels and in a
single colour.

Composition: mark centred in a square canvas with generous padding (about 15% on each
side), 1024x1024. No text, no letters, no tagline, no mockup, no device frame, no
watermark.

Give me four distinct variations.
```

## Follow-ups, after choosing one

```
Keep this exact mark. Give me the same mark in pure white on a transparent background.
```

```
Keep this exact mark. Give me the same mark in #4fc9bb on a transparent background.
```

```
Keep this exact mark. Put the wordmark "kong-eyes" to its right in a geometric
sans-serif typeface, lowercase, warm off-white #ece9e2, with the hyphen in #4fc9bb.
Warm near-black #1d1b1a background, 2400x800.
```

## Notes

- No gorilla on purpose: the name points at Kong, whose own logo is a gorilla. A similar mark
  would be a problem in front of Kong or a customer.
- Gemini returns raster images. The favicon and the dashboard header need an SVG, redrawn from
  the chosen variation.
