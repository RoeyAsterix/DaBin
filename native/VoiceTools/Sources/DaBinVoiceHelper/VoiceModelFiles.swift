import Foundation

// Immutable model-file sizes and SHA-256 (LFS) / Git blob SHA-1 (small files).
// Generated from the official Hugging Face API at the pinned revisions.
enum VoiceModelFiles {
    struct Entry { let path: String; let bytes: Int64; let hash: String; let usesSHA256: Bool }
    static let english: [Entry] = [
        Entry(path: "Decoder.mlmodelc/analytics/coremldata.bin", bytes: 243, hash: "46de1a6fe2e49d19a2125bc91acf020df7f2aea84ba821532aade8427a440b05", usesSHA256: true),
        Entry(path: "Decoder.mlmodelc/coremldata.bin", bytes: 554, hash: "d200ca07694a347f6d02a3886a062ae839831e094e443222f2e48a14945966a8", usesSHA256: true),
        Entry(path: "Decoder.mlmodelc/metadata.json", bytes: 3427, hash: "e3a08d21a5d1577db2bedd1749ea0ddae5d21b73", usesSHA256: false),
        Entry(path: "Decoder.mlmodelc/model.mil", bytes: 13106, hash: "167cc9db34dd7828e0e61eab40d6a09f8a234d30", usesSHA256: false),
        Entry(path: "Decoder.mlmodelc/weights/weight.bin", bytes: 14429952, hash: "27d26890221d82322c1092fd99d7b40578e435d5cf4b83c887c42603caf97aba", usesSHA256: true),
        Entry(path: "Encoder.mlmodelc/analytics/coremldata.bin", bytes: 243, hash: "42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105", usesSHA256: true),
        Entry(path: "Encoder.mlmodelc/coremldata.bin", bytes: 485, hash: "4def7aa848599ad0e17a8b9a982edcdbf33cf92e1f4b798de32e2ca0bc74b030", usesSHA256: true),
        Entry(path: "Encoder.mlmodelc/metadata.json", bytes: 2926, hash: "c87f9eb24e76b8e518dc1fbead46c8c0029d3925", usesSHA256: false),
        Entry(path: "Encoder.mlmodelc/model.mil", bytes: 959769, hash: "93d1301ccde7c2ca447af6c01ab05bfda5a5dd2c", usesSHA256: false),
        Entry(path: "Encoder.mlmodelc/weights/weight.bin", bytes: 445187200, hash: "4adc7ad44f9d05e1bffeb2b06d3bb02861a5c7602dff63a6b494aed3bf8a6c3e", usesSHA256: true),
        Entry(path: "JointDecision.mlmodelc/analytics/coremldata.bin", bytes: 243, hash: "f1183ba213bb94a918c8d2cad19ab045320618f97f6ca662245b3936d7b090f7", usesSHA256: true),
        Entry(path: "JointDecision.mlmodelc/coremldata.bin", bytes: 534, hash: "e2c6752f1c8cf2d3f6f26ec93195c9bfa759ad59edf9f806696a138154f96f11", usesSHA256: true),
        Entry(path: "JointDecision.mlmodelc/metadata.json", bytes: 2936, hash: "db3b2bc33cfda6f7cd1073d21182446180e53f94", usesSHA256: false),
        Entry(path: "JointDecision.mlmodelc/model.mil", bytes: 9722, hash: "339c35b303b074de7fe047bb099311a4cc08cf53", usesSHA256: false),
        Entry(path: "JointDecision.mlmodelc/weights/weight.bin", bytes: 3453388, hash: "ca22a65903a05e64137677da608077578a8606090a598abf4875fa6199aaa19d", usesSHA256: true),
        Entry(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", bytes: 243, hash: "03ab3c1327a054c54c07a40325db967ec574f2c91dcc8192bfa44aa561bcf2d8", usesSHA256: true),
        Entry(path: "Preprocessor.mlmodelc/coremldata.bin", bytes: 494, hash: "d88ea1fc349459c9e100d6a96688c5b29a1f0d865f544be103001724b986b6d6", usesSHA256: true),
        Entry(path: "Preprocessor.mlmodelc/metadata.json", bytes: 2974, hash: "887f7d4adc6d7f933686f7b984e23a47b45f57e3", usesSHA256: false),
        Entry(path: "Preprocessor.mlmodelc/model.mil", bytes: 27166, hash: "e94cce4bc7fbf55e55788449bf067ffe09a5ca91", usesSHA256: false),
        Entry(path: "Preprocessor.mlmodelc/weights/weight.bin", bytes: 298880, hash: "a5f7df6c7f47147ae9486fe18cc7792f9a44d093ec3c6a11e91ef2dc363c48dc", usesSHA256: true),
        Entry(path: "parakeet_vocab.json", bytes: 18762, hash: "a111d3bd29d44781c4588447c3eac1ea549cb1f1", usesSHA256: false),
    ]
    static let speakers: [Entry] = [
        Entry(path: "Embedding.mlmodelc/analytics/coremldata.bin", bytes: 243, hash: "8d6706436639b53830b4dbe8aaf9c9a843f7f582d63e16f3cb8bb7c6ccd58682", usesSHA256: true),
        Entry(path: "Embedding.mlmodelc/coremldata.bin", bytes: 704, hash: "4a705bac27d151d9642f37609296042a15602a42253039e0921dc9e75da7e004", usesSHA256: true),
        Entry(path: "Embedding.mlmodelc/metadata.json", bytes: 2818, hash: "71c70e8c4972bbba271728ee32d9629a31498976", usesSHA256: false),
        Entry(path: "Embedding.mlmodelc/model.mil", bytes: 78432, hash: "39c8175875111f64245779cecad5185968a6db34", usesSHA256: false),
        Entry(path: "Embedding.mlmodelc/weights/weight.bin", bytes: 13412288, hash: "99356b2985b8d43880a657024d941d450b38820451ccff903f76ed4e52d1868b", usesSHA256: true),
        Entry(path: "FBank.mlmodelc/analytics/coremldata.bin", bytes: 243, hash: "0e8bd3a8b82ac123580989f490e4d9245127c535857630b543311268accc3f0a", usesSHA256: true),
        Entry(path: "FBank.mlmodelc/coremldata.bin", bytes: 853, hash: "57ac436bb0671cbb5527a339134d695f752eb77f7a18966b93c6835335595759", usesSHA256: true),
        Entry(path: "FBank.mlmodelc/metadata.json", bytes: 3409, hash: "b48f04253ef4cd5f92ef76453c57d82ccee3ba31", usesSHA256: false),
        Entry(path: "FBank.mlmodelc/model.mil", bytes: 15667, hash: "0e01e8a188d4fe7ee97866948c2ee159fe505248", usesSHA256: false),
        Entry(path: "FBank.mlmodelc/weights/weight.bin", bytes: 1776896, hash: "9e83fdd3ea78064b078069e4d9141603c61c47a27fd19e7e3142ff7476f8db36", usesSHA256: true),
        Entry(path: "PldaRho.mlmodelc/analytics/coremldata.bin", bytes: 243, hash: "8940ea6044dbcbefa22da8cc41e0b485e1fb5ed89aecaf37c6e0c483a97ddcd7", usesSHA256: true),
        Entry(path: "PldaRho.mlmodelc/coremldata.bin", bytes: 763, hash: "4d9741477f721c79b09fcdfe455110c4b7d4272e2de3496bf1729d966d3ee418", usesSHA256: true),
        Entry(path: "PldaRho.mlmodelc/metadata.json", bytes: 2749, hash: "b964649416a95f0d8b3f7155a9a1ef46b79543aa", usesSHA256: false),
        Entry(path: "PldaRho.mlmodelc/model.mil", bytes: 7613, hash: "30c6a1b1bfb5a5a2a9498d52c9529c15ba9e3917", usesSHA256: false),
        Entry(path: "PldaRho.mlmodelc/weights/weight.bin", bytes: 200192, hash: "80f7d229202636d372428c90596f11a91545f07da77259f07153aaf225914a36", usesSHA256: true),
        Entry(path: "Segmentation.mlmodelc/analytics/coremldata.bin", bytes: 243, hash: "64265f8e7ad41a5f68d630c15288c2499cca5892ad49e20096819cdeac004cdb", usesSHA256: true),
        Entry(path: "Segmentation.mlmodelc/coremldata.bin", bytes: 812, hash: "ea51481b8bd3e496ad3cf16f066ddaa37f20e8772eaac76b3393c28de20e06bc", usesSHA256: true),
        Entry(path: "Segmentation.mlmodelc/metadata.json", bytes: 3410, hash: "604d6f1f829f47120b5d291825e28a7ee01b5d18", usesSHA256: false),
        Entry(path: "Segmentation.mlmodelc/model.mil", bytes: 43063, hash: "60b457187b267fd64cd00410f4165d218c4fe7d7", usesSHA256: false),
        Entry(path: "Segmentation.mlmodelc/weights/weight.bin", bytes: 5959360, hash: "c3189a64946c75bc24fcb98afe89ad78c52bdbadfdf65e857fb1b81e2cc9fbb2", usesSHA256: true),
        Entry(path: "plda-parameters.json", bytes: 89416, hash: "104dc2572aec3eb7d606a619fa738cdc43824cff", usesSHA256: false),
    ]
}
