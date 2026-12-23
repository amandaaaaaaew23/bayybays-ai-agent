"""Perakitan system prompt bertier dengan budget char yang ditegakkan.

Tier stable: persona + aturan inti (jarang berubah, ramah cache).
Tier context: USER.md + MEMORY.md (snapshot terkurasi) + indeks skill.
Isi skill penuh tidak masuk prompt — hanya indeksnya; model memuat
isinya on-demand lewat load_skill (pola Hermes/Muse).
"""
from __future__ import annotations

from typing import Optional

_MARKER = "\n…[terpotong]"

_CORE_RULES = (
    "Aturan inti: bertindak lewat tool bila tersedia, jangan mengarang "
    "hasil tool, sebut bukti untuk klaim faktual, dan berhenti bertanya "
    "hanya untuk keputusan yang memang milik user."
)


def truncate_at_word(text: str, limit: int) -> str:
    """Potong teks ke <= limit char, sebisa mungkin di batas kata."""
    if limit <= 0:
        return ""
    if len(text) <= limit:
        return text
    if limit <= len(_MARKER):
        return _MARKER[:limit]
    cut = text[: limit - len(_MARKER)]
    boundary = max(cut.rfind("\n"), cut.rfind(" "))
    if boundary > len(cut) // 2:
        cut = cut[:boundary]
    return cut.rstrip() + _MARKER


def build_system_prompt(
    persona: str,
    user_md: str = "",
    memory_md: str = "",
    skill_index: Optional[list[dict]] = None,
    *,
    budget_chars: int = 8000,
) -> str:
    """Rakit system prompt; hasil akhir tidak pernah melebihi budget.

    Prioritas budget: persona+aturan > indeks skill > USER/MEMORY
    (dibagi rata dari sisa). USER/MEMORY dipotong dengan penanda,
    bukan diam-diam.
    """
    stable = persona.strip() + "\n\n" + _CORE_RULES

    skills_block = ""
    if skill_index:
        lines = ["Skill tersedia (muat isi penuh dengan load_skill bila relevan):"]
        for skill in skill_index:
            lines.append(f"- {skill['name']}: {skill.get('description', '')}")
        skills_block = "\n".join(lines)

    fixed = len(stable) + (len(skills_block) + 2 if skills_block else 0)
    # Sisihkan ruang untuk judul section USER/MEMORY.
    remaining = max(0, budget_chars - fixed - 40)
    share = remaining // 2
    user_part = truncate_at_word(user_md.strip(), share) if user_md.strip() else ""
    memory_part = (
        truncate_at_word(memory_md.strip(), remaining - len(user_part))
        if memory_md.strip() else ""
    )

    sections = [stable]
    if user_part:
        sections.append("## Tentang user (USER.md)\n" + user_part)
    if memory_part:
        sections.append("## Memori (MEMORY.md)\n" + memory_part)
    if skills_block:
        sections.append("## Skill\n" + skills_block)

    prompt = "\n\n".join(sections)
    if len(prompt) > budget_chars:  # persona sendiri kebesaran: potong terakhir
        prompt = truncate_at_word(prompt, budget_chars)
    return prompt
