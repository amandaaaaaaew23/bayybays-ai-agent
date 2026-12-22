# RONDE156 Privacy Threat Model
Baseline c8a8725. Aturan final satu otorisasi `PrivacyRecallAuthorization156`: Public→Public, Personal→Public+Personal, Secret→tanpa recall gateway umum (hanya rute secret terotorisasi lokal/API `canHandleSecretChat`). Data tanpa label=Personal fail-closed. Label tidak diturunkan untuk lolos filter.
Ancaman: Personal menyeberang ke Public via assemble/search/sync-recall/FTS/playbook/legacy/subagent/graph/fallback; Secret masuk prompt/log/evidence/cache/payload sync; argumen tool memalsukan recall; cache recall beda privasi; migrasi/ekspor-impor menurunkan label; editor downgrade; PC sync mengirim Secret.
Di luar cakupan: ekspor manual user, backup Drive user, isi chat itu sendiri, tool output yang user minta di chat tersebut.
