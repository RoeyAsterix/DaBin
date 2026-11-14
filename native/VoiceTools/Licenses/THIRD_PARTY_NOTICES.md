# DaBin local speech acknowledgments

DaBin's optional speech models run on the user's Mac. DaBin does not modify or fine-tune these model files; their upstream authors converted them to Core ML. The app downloads only the pinned, supported artifact sets below, after an explicit setup action. Attribution does not imply endorsement by any rights holder.

- **FluidAudio 0.17.7**, Fluid Inference contributors: Apache License 2.0. Source: https://github.com/FluidInference/FluidAudio/tree/503b4bd1bbf7220882de39fe8ae6716aae4132da. License: `FluidAudio-LICENSE.txt`.
- **Parakeet TDT 0.6B v2**, NVIDIA; Core ML conversion by Fluid Inference: Creative Commons Attribution 4.0 International. Original model: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2. Converted model: https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml/tree/ee09c569f73759e6d44c9bd16766f477b2b36d39. Model card: `Parakeet-v2-MODEL-CARD.md`.
- **Community-1 speaker diarization**, pyannote, WeSpeaker authors, BUT Speech@FIT and Fluid Inference: the supported Community-1 artifacts used here are Creative Commons Attribution 4.0 International. Exact scope and conversion attribution: `Community-1-NOTICE.md`. Source: https://huggingface.co/pyannote/speaker-diarization-community-1. Core ML distribution: https://huggingface.co/FluidInference/speaker-diarization-coreml/tree/df2625ac79a7ac6b65ad868fee6d80f320da4232. DaBin uses Segmentation, FBank, Embedding, PldaRho and plda-parameters.json; it does not use the separately scoped legacy online diarizer artifacts.
- **fastcluster**, Daniel Müllner and Google Inc.: BSD 2-Clause; `fastcluster-LICENSE.md`.
- **VBx**, Brno University of Technology / BUT Speech@FIT: `vbx-LICENSE.md`.

CC-BY-4.0 license: https://creativecommons.org/licenses/by/4.0/ and `CC-BY-4.0.txt`.

Relevant research attribution: Alexis Plaquet and Hervé Bredin, *Powerset multi-class cross entropy loss for neural speaker diarization*, INTERSPEECH 2023; Hongji Wang and colleagues, *Wespeaker: A research and production oriented speaker embedding learning toolkit*, ICASSP 2023; Federico Landini, Jan Profant, Mireia Diez and Lukas Burget, *Bayesian HMM clustering of x-vector sequences (VBx) in speaker diarization*, Computer Speech & Language, 2022.
