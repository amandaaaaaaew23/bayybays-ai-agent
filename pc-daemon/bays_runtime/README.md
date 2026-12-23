# bays_runtime — rumah agent opsional bays.Ai

Runtime agent Python (murni stdlib 3.11+) yang berjalan di PC/VM,
bukan di iPhone. Perpaduan tiga pola:

- **Hermes** — satu loop model-led, tool registry + toolset per tugas,
  skill index di prompt (isi `SKILL.md` dimuat on-demand), memory
  terkurasi `MEMORY.md`/`USER.md` di workspace.
- **DeepSeek Harness** — session log append-only JSONL dengan invarian
  *model-visible means logged*, tool pipeline
  pre-hook → guard monotonik → approval → execute → post-hook,
  `MockLLM` untuk test/replay deterministik.
- **Muse** — workspace persisten sebagai rumah agent, approval wajib
  untuk tool mutating (fail-closed), satu model dipin per run dan
  fallback provider selalu tercatat sebagai event.

Sengaja tidak ada classifier keyword/planner template: model yang
memutuskan langkah, kode hanya menjaga budget, izin, dan pencatatan.

## Cara pakai

```python
from pathlib import Path
from bays_runtime import (
    AgentLoop, SessionLog, ToolPipeline, ToolRegistry,
    build_system_prompt, load_skill_index, register_builtin_tools,
)

workspace = Path("~/bays-workspace").expanduser()
registry = register_builtin_tools(ToolRegistry(), workspace)
pipeline = ToolPipeline(
    registry,
    approval_callback=lambda name, args, ctx: True,  # ganti dgn UI approval
)

def llm(messages, tools):
    # Panggil provider model di sini; kembalikan
    # {"content": str, "tool_calls": [{"name": ..., "args": {...}}]}
    # Lempar ProviderError bila provider gagal (memicu fallback tercatat).
    ...

loop = AgentLoop(
    llm, pipeline,
    SessionLog(workspace / "session.jsonl"),
    model_id="model-utama",
    system_prompt=build_system_prompt(
        "Kamu adalah bays, agent pribadi Bayu.",
        user_md=(workspace / "USER.md").read_text() if (workspace / "USER.md").exists() else "",
        memory_md=(workspace / "MEMORY.md").read_text() if (workspace / "MEMORY.md").exists() else "",
        skill_index=load_skill_index(workspace / "skills"),
    ),
    toolset="core",
)
print(loop.run("berapa 6*7? lalu simpan hasilnya ke memori"))
```

Test (dari folder `pc-daemon/`):

```sh
python3 -m unittest discover -s tests -v
```

## Batas jujur

- **Belum terhubung** ke aplikasi iOS maupun daemon lama
  (`bays_daemon.py` / `bayybays_pcd.py` tidak diubah). Ini fondasi
  runtime-nya; transport (WSS + pairing + approval card di iPhone)
  adalah pekerjaan berikutnya.
- Belum ada adapter provider model asli — `llm` adalah callable yang
  disuntikkan pemanggil. `MockLLM` hanya untuk test/replay.
- Toolset `browser` belum punya tool bawaan; tool browser/plugin
  mendaftarkan dirinya ke registry nanti.
- Timeout tool memakai thread: panggilan yang menggantung tidak bisa
  dibunuh paksa, tapi loop tidak ikut menggantung.
- Compaction bersifat ekstraktif sederhana (bukan ringkasan model),
  dan estimasi token adalah char/4.
- `memory_search` ronde165: klaim antar sesi (`memory/claims.jsonl`)
  dicari dengan stemming Indonesia + sinonim + TF-IDF berambang
  relevansi; belum embedding sejati (keputusan sadar, lihat
  `RONDE165-MEMORY-CONTINUITY.md` di root repo).
- Memori antar sesi: beri `AgentLoop` parameter `memory_store=
  ClaimStore(workspace/"memory"/"claims.jsonl")` dan
  `extractor_llm=llm` agar blok terkurasi ikut chat baru dan review
  pass ekstraksi fakta jalan sesudah tiap run (chat secret tidak
  diekstrak; gagal ekstraksi tidak menggagalkan jawaban).
