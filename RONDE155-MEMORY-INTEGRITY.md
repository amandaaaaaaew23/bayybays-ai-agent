# Ronde155 Memory Integrity

Audit: 4 store (memoriesV3, settings.memories legacy, UnifiedSync, SQLite FTS). Perbaikan: recallMemory154 privacy-aware authorizedRank (public0/personal1, secret tidak pernah), dedupe normalized, legacy fallback hanya chat non-secret cap20 tanpa raw secret teredaksi, tombstone record basi tidak resurrect. memoriesV3 tetap canonical UI, sync turunan. Sisa: FTS tanpa sensitivity/source-id, PC sync secret, editor downgrade, migrasi legacy sekali belum, recall embedding belum. Tes emulator ronde155_01-03 PASS; device belum.
