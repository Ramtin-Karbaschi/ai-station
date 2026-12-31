#!/usr/bin/env python3
"""Separate agent profiles from models in the pinned Open WebUI picker."""

import hashlib
import sys
from pathlib import Path


EXPECTED_SHA256 = "f1f968b5a3adc25fdeb1e83e70932ca51a6e31467c509e15e2238fc3e4a4bcea"
PICKER = "_app/immutable/chunks/kJZKosON.js"
ASSET_PREFIX = "/_app/immutable/"
CLASSIFY = """
function stationIsAgent(item) {
    const model = item?.model;
    if (model?.agent || item?.value?.startsWith("agent:")) return true;
    const tags = model?.tags ?? model?.info?.meta?.tags ?? [];
    return model?.preset === true && tags.some(tag => tag.name?.toLowerCase() === "agent");
}
"""
CONTROLS = """
var stationBar = P('<div class="px-2 pb-1.5" role="group" data-station-model-kinds><div class="flex gap-1"><button type="button" class="focus-ring rounded-md px-2 py-1 text-xs"></button><button type="button" class="focus-ring rounded-md px-2 py-1 text-xs"></button><button type="button" class="focus-ring rounded-md px-2 py-1 text-xs"></button></div><style>[data-station-model-kinds] button{opacity:.7}[data-station-model-kinds] button[aria-pressed=true]{background:color-mix(in srgb,currentColor 12%,transparent);opacity:1;font-weight:600}[data-station-agent]::after{content:attr(data-station-agent);flex:none;font-size:.6875rem;line-height:1rem;margin-inline-start:.35rem;padding-inline:.35rem;border-radius:.375rem;background:color-mix(in srgb,currentColor 10%,transparent)}</style></div>')();
var stationChoices = ["all", "models", "agents"];
var stationLabels = ["All", "Models", "Agents"];
stationBar.setAttribute("aria-label", a().t("Model type"));
for (const [stationIndex, stationButton] of Array.from(stationBar.firstElementChild.children).entries()) {
    re("click", stationButton, () => {
        d(stationKind, stationChoices[stationIndex]);
        d(N, 0);
        d(lt, 0);
        if (e(nt)) e(nt).scrollTop = 0;
    });
    V(() => {
        stationButton.textContent = a().t(stationLabels[stationIndex]);
        stationButton.setAttribute("aria-pressed", String(e(stationKind) === stationChoices[stationIndex]));
    });
}
V(() => { stationBar.hidden = !e(stationAgents); });
v(ta, stationBar);
"""

STATE = 'let g=z(""),M=z(""),A=z("")'
DERIVED = "Z(()=>(e(M),e(S),e(A),e(ee),l(Y()),l(Le())),()=>{d(p,"
HIDDEN_FILTER = '.filter(t=>Le()||!(t.model?.info?.meta?.hidden??!1)))}),Z(()=>e(M)'
RESULTS = "var At=w(pe,2),ta=m(At);"
ITEM = 'B(O,"aria-label",f),B(O,"aria-describedby"'


def patch_text(text: str, *, expected_sha256: str = EXPECTED_SHA256) -> str:
    if hashlib.sha256(text.encode()).hexdigest() != expected_sha256:
        raise ValueError("Unexpected Open WebUI model picker chunk")
    for anchor, replacement in (
        ("function Cr(T,n)", CLASSIFY + "function Cr(T,n)"),
        (STATE, 'let stationKind=z("all"),stationAgents=Q(()=>(Y()??[]).some(t=>(Le()||!t.model?.info?.meta?.hidden)&&stationIsAgent(t)));' + STATE),
        (DERIVED, DERIVED.replace("l(Le())", "l(Le()),e(stationKind),e(stationAgents)")),
        (HIDDEN_FILTER, HIDDEN_FILTER.replace(
            '!(t.model?.info?.meta?.hidden??!1))',
            '!(t.model?.info?.meta?.hidden??!1)).filter(t=>!e(stationAgents)||e(stationKind)==="all"||stationIsAgent(t)===(e(stationKind)==="agents"))',
        )),
        (RESULTS, RESULTS + CONTROLS),
        (ITEM, ITEM.replace('B(O,"aria-label",f),', 'B(O,"aria-label",stationIsAgent(i())?s().t("Select {{modelName}} agent",{modelName:i().label}):f),B(O,"data-station-agent",stationIsAgent(i())?s().t("Agent"):void 0),')),
    ):
        if text.count(anchor) != 1:
            raise ValueError(f"Expected one model picker anchor: {anchor[:85]}")
        text = text.replace(anchor, replacement)
    return text


def patch_build(build: Path) -> None:
    source = build / PICKER
    patched = patch_text(source.read_text(encoding="utf-8"))
    index = build / "index.html"
    html = index.read_text(encoding="utf-8")
    if html.count('import("/_app/immutable/entry/') != 2:
        raise ValueError("Unexpected Open WebUI frontend entry points")
    version = "station-" + hashlib.sha256(patched.encode()).hexdigest()[:16]
    asset_path = build / "_app" / version
    asset_path.mkdir()
    (asset_path / "immutable").symlink_to("../immutable", target_is_directory=True)
    source.write_text(patched, encoding="utf-8")
    index.write_text(html.replace(ASSET_PREFIX, f"/_app/{version}/immutable/"), encoding="utf-8")


if __name__ == "__main__":
    patch_build(Path(sys.argv[1]))
