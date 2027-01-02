#!/usr/bin/env python3
"""共有メニューのショートカット「Sonomiで開く」を作り、署名して Sonomi/Resources に置く。

使い方（Mac で）: python3 docs/open-in-sonomi/make-shortcut.py
署名には Apple のサーバーとの通信が要る。署名のないショートカットは、iPhone で追加できない。
"""
import pathlib
import plistlib
import subprocess
import tempfile

OPEN = "sonomi://open?link="
LINKS, ENCODED = "6F0E7A52-3C0B-4D2C-9B57-0D5B7C1E1A01", "6F0E7A52-3C0B-4D2C-9B57-0D5B7C1E1A02"


def text(before, value):
    """値を後ろに差し込んだ文字列"""
    return {
        "Value": {
            "string": before + "\ufffc",
            "attachmentsByRange": {f"{{{len(before)}, 1}}": value},
        },
        "WFSerializationType": "WFTextTokenString",
    }


def result(uuid, name):
    """前の操作の結果"""
    return {"Type": "ActionOutput", "OutputUUID": uuid, "OutputName": name}


def action(name, **parameters):
    return {"WFWorkflowActionIdentifier": f"is.workflow.actions.{name}", "WFWorkflowActionParameters": parameters}


shortcut = {
    "WFWorkflowClientVersion": "2605.0.5",
    "WFWorkflowMinimumClientVersion": 900,
    "WFWorkflowMinimumClientVersionString": "900",
    "WFWorkflowHasOutputFallback": False,
    "WFWorkflowHasShortcutInputVariables": True,
    # ピンク地に音符
    "WFWorkflowIcon": {"WFWorkflowIconStartColor": 3980825855, "WFWorkflowIconGlyphNumber": 59790},
    "WFWorkflowImportQuestions": [],
    "WFWorkflowOutputContentItemClasses": [],
    # 共有メニューに、リンクを共有したときだけ出す
    "WFWorkflowTypes": ["ActionExtension"],
    "WFWorkflowInputContentItemClasses": ["WFURLContentItem"],
    "WFWorkflowActions": [
        # 共有されたものは文字列に差し込んで渡す（変数のまま渡すと、リンクが空になる）
        action("detect.link", UUID=LINKS, WFInput=text("", {"Type": "ExtensionInput"})),
        action("urlencode", UUID=ENCODED, WFEncodeMode="Encode", WFInput=text("", result(LINKS, "URL"))),
        action("openurl", WFInput=text(OPEN, result(ENCODED, "URL Encoded Text"))),
        # 結果を返さない（返すと、出力してよいかを聞かれることがある）
        action("nothing"),
    ],
}

output = pathlib.Path(__file__).resolve().parents[2] / "Sonomi/Resources/OpenInSonomi.shortcut"
output.parent.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory() as folder:
    plain = pathlib.Path(folder) / "plain.shortcut"
    plain.write_bytes(plistlib.dumps(shortcut, fmt=plistlib.FMT_BINARY))
    signed = pathlib.Path(folder) / "signed.shortcut"
    # 署名はときどき理由なく失敗するので、何度か試す
    for _ in range(4):
        if subprocess.run(["shortcuts", "sign", "--mode", "anyone", "--input", plain, "--output", signed]).returncode == 0:
            break
    else:
        raise SystemExit("署名できませんでした")
    # 署名コマンドが書き出したファイルは、数分後に消えることがある。中身だけを写して残す
    output.write_bytes(signed.read_bytes())
print(output)
