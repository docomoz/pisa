#!/usr/bin/env python3
"""Compare local ASR outputs against fixed references; never reads the meeting library.

The default corpus uses macOS speech synthesis. --corpus accepts a JSON list of
{name, reference, samples: [16 kHz mono floats], context?, track?} for a separately
licensed or user-supplied corpus. WER ignores punctuation, case and ё/е only.
"""
import argparse
import array
import json
import pathlib
import random
import re
import subprocess
import sys
import tempfile
import wave


def words(text):
    return re.findall(r"[^\W_]+", text.lower().replace("ё", "е"))


def distance(reference, actual):
    previous = list(range(len(actual) + 1))
    for i, word in enumerate(reference, 1):
        current = [i]
        for j, candidate in enumerate(actual, 1):
            current.append(min(current[-1] + 1, previous[j] + 1,
                               previous[j - 1] + (word != candidate)))
        previous = current
    return previous[-1]


def char_sequence(text):
    return " ".join(words(text))


def char_distance(reference, actual):
    ref, act = char_sequence(reference), char_sequence(actual)
    previous = list(range(len(act) + 1))
    for i, ch in enumerate(ref, 1):
        current = [i]
        for j, cand in enumerate(act, 1):
            current.append(min(current[-1] + 1, previous[j] + 1,
                               previous[j - 1] + (ch != cand)))
        previous = current
    return previous[-1], len(ref)


BRAND_APOSTROPHE_LEAK = re.compile(
    r"\b(?:Jira|Kafka|Figma|Grafana|ClickHouse|Confluence|Kubernetes|Docker|GitHub|Slack|Telegram|Notion|HeadHunter|Okta|Kibana|Redis|Postgres|YClients)['’][а-яё]+\b",
    re.IGNORECASE,
)
FOREIGN_CYRILLIC_LEAK = re.compile(r"[іїєґІЇЄҐўЎ]")


def synthetic_corpus(root):
    phrases = [
        ("opening-greeting", "Привет.", 170, ""),
        ("short-yes", "Да.", 170, ""),
        ("short-no", "Нет, не надо.", 170, ""),
        ("repetitions", "Да, да, да, всё верно. Мы проверили поиск, проверили карточки, проверили маршруты. Нет, нет, переносить встречу не надо.", 185, ""),
        ("vocabulary", "На следующей встрече обсудим бронегис и геопэй. Проверим бронегис в четверг.", 150, "Бронегис, Геопэй"),
        ("fast-speech", "Коллеги, давайте сначала договоримся о критериях качества. Если пользователь не находит нужную организацию, он просто уходит в другое приложение. Поэтому мы проверяем не только скорость ответа, но и полноту результатов, правильность адресов и актуальность времени работы.", 220, ""),
        ("long-turn", "Я предлагаю сначала проверить результаты эксперимента и только после этого принимать решение о запуске. Нам важно понять, почему пользователи закрывают карточку организации и возвращаются к поиску. Возможно, им не хватает фотографий, а возможно, они просто не видят нужную кнопку. Давайте отдельно посмотрим новые города, сравним мобильное приложение с сайтом и обсудим выводы на следующей встрече. Если данных окажется недостаточно, продлим эксперимент ещё на неделю.", 180, ""),
        ("english", "Please send the updated report before Friday. We will discuss the launch at our next meeting.", 170, "Северный Атлас, Геопэй"),
        ("numeric-vocabulary", "Проверим поиск внутри 2ГИС'а и обсудим результаты.", 170, "2ГИС"),
        ("numeric-nominative", "Наша компания 2ГИС работает в Новосибирске.", 170, "2ГИС"),
        ("spoken-english-vocabulary", "Передадим данные в YClients и обсудим Retail Media.", 170, "YClients, Retail Media"),
        ("spoken-acronyms", "Это B2C продукт. Посчитаем PNL'ку.", 170, "B2C, PNL"),
        ("dictionary-near-misses", "Покажите панель. Эти клиенты уже пришли. Откройте пенал.", 170, "YClients, Retail Media, B2C, PNL"),
        ("json-and-name", "Джейсон предложил сохранить ответ в формате JSON. Потом Джейсон прислал файл.", 166, ""),
        ("cyrillic-acronym", "Мы познакомились с руководителем ЦРТС. Мы можем сделать встречу.", 170, "ЦРТС, Анжела"),
        ("cyrillic-name", "Обсудим с Анжелой детали и вернёмся с ответом.", 170, "ЦРТС, Анжела"),
        ("spoken-subtitle-credit", "Субтитры сделал Михаил.", 170, ""),
        ("spoken-outro", "Продолжение следует.", 170, ""),
        ("it-oblique-latin-brands", "Завели задачу в Jira, забрали события из Kafka и посмотрели макеты с Figma.", 165, "Jira, Kafka, Figma"),
        ("it-tools-oblique", "Открыли задачу в GitHub, написали в Telegram и выкатили сервис в Docker.", 165, "GitHub, Telegram, Docker"),
        ("it-cyrillic-override", "Посмотрели таблицу в Кликхаусе и интеграцию со Сбером.", 150, "Кликхаус, Сбер"),
        ("it-homonyms-negative-control", "Я напишу Вике про редис в салате. Мы живём в мире, а в порту наняли докера.", 165, "Wiki, Redis, Miro, Docker"),
        ("it-colloquial-and-compounds", "Выкатили в кубере, провели код-ревью и обновили дизайн-систему.", 165, "Kubernetes, код-ревью, дизайн-система"),
    ]
    fixtures = []
    for name, reference, rate, context in phrases:
        aiff, wav = root / (name + ".aiff"), root / (name + ".wav")
        voice = "Samantha" if name == "english" else "Milena (Russian (Russia))"
        spoken = reference.replace("2ГИС'а", "два гиса") if name == "numeric-vocabulary" else reference
        if name == "numeric-nominative":
            spoken = reference.replace("2ГИС", "два гис")
        if name == "spoken-english-vocabulary":
            spoken = reference.replace("YClients", "вай клиентс").replace("Retail Media", "ритейл медиа")
        if name == "spoken-acronyms":
            spoken = reference.replace("B2C", "би ту си").replace("PNL'ку", "пи эн эльку")
        if name == "cyrillic-acronym":
            spoken = reference.replace("ЦРТС", "цэ эр тэ эс")
        if name == "json-and-name":
            spoken = reference.replace("JSON", "джейсон")
        if name == "it-oblique-latin-brands":
            spoken = reference.replace("Jira", "джире").replace("Kafka", "кафки").replace("Figma", "фигмой")
        if name == "it-tools-oblique":
            spoken = reference.replace("GitHub", "гитхабе").replace("Telegram", "телеграме").replace("Docker", "докере")
        if name == "it-cyrillic-override":
            spoken = reference.replace("Кликхаусе", "клик хаусе")
        if name == "it-colloquial-and-compounds":
            spoken = reference.replace("код-ревью", "код ревью").replace("дизайн-систему", "дизайн систему")
        subprocess.run(["say", "-v", voice, "-r", str(rate), "-o", str(aiff), spoken], check=True)
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)], check=True)
        with wave.open(str(wav), "rb") as audio:
            assert audio.getframerate() == 16000 and audio.getnchannels() == 1 and audio.getsampwidth() == 2
            pcm = array.array("h", audio.readframes(audio.getnframes()))
        if sys.byteorder != "little":
            pcm.byteswap()
        samples = [0.] * 4000 + [value / 32768 for value in pcm] + [0.] * 4000
        required = {"json-and-name": ["JSON", "Джейсон"],
                    "spoken-english-vocabulary": ["YClients", "Retail Media"],
                    "spoken-acronyms": ["B2C", "PNL"],
                    "cyrillic-acronym": ["ЦРТС"],
                    "cyrillic-name": ["с Анжелой"],
                    "it-oblique-latin-brands": ["Jira", "Kafka", "Figma"],
                    "it-tools-oblique": ["GitHub", "Telegram", "Docker"],
                    "it-cyrillic-override": ["Кликхаусе", "Сбером"],
                    "it-colloquial-and-compounds": ["кубере", "код-ревью", "дизайн-систему"]}.get(name, [])
        forbidden = {"dictionary-near-misses": ["YClients", "Retail Media", "B2C", "PNL"],
                     "it-cyrillic-override": ["ClickHouse"],
                     "it-homonyms-negative-control": ["Wiki", "Redis", "Miro", "Docker"],
                     "it-colloquial-and-compounds": ["Kubernetes"]}.get(name, [])
        # The fixed microphone fixtures currently lose one conjunction or
        # inflection; keep those errors in WER and require every canonical term.
        max_errors = 0
        if name in {"long-turn", "spoken-english-vocabulary", "spoken-acronyms"}:
            max_errors = 1
        elif name in {"it-oblique-latin-brands", "it-tools-oblique", "it-cyrillic-override",
                      "it-homonyms-negative-control", "it-colloquial-and-compounds"}:
            max_errors = 2
        fixtures.append(dict(name=name, reference=reference, samples=samples, context=context,
                             required_spellings=required, forbidden_spellings=forbidden,
                             maximum_errors=max_errors))
    # Preserve genuine English sentences. The explicit Russian conversation
    # preference spells short affirmatives/fillers in Russian even when the
    # recognizer uses their English spelling. Keep identical audio for both.
    anchor = next(fixture for fixture in fixtures if fixture["name"] == "numeric-vocabulary")
    replies = [(f"english-reply-{index}", reply, {"Okay.": "Окей.", "Yes.": "Да.", "Sorry.": "Сорри."}.get(reply, reply), "Samantha", "2ГИС")
               for index, reply in enumerate(["Thank you.", "All right.", "And what?", "Friends.", "Okay.", "Yes.",
                                               "Sorry.", "Sorry, I cannot attend the meeting today.", "Exactly.", "Let's eat."])]
    replies.extend([("english-challenge", "Challenge them.", "Challenge them.", "Samantha", "2ГИС"),
                    ("portuguese-reply", "Transformação.", "Неразборчиво", "Luciana", "2ГИС")])
    replies.append(("short-dictionary-name", "Конфлюенс.", "Confluence.", "Milena (Russian (Russia))", "2ГИС, Confluence"))
    for name, spoken, reply, voice, context in replies:
        aiff, wav = root / f"{name}.aiff", root / f"{name}.wav"
        subprocess.run(["say", "-v", voice, "-r", "170", "-o", str(aiff), spoken], check=True)
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)], check=True)
        with wave.open(str(wav), "rb") as audio:
            pcm = array.array("h", audio.readframes(audio.getnframes()))
        if sys.byteorder != "little":
            pcm.byteswap()
        samples = anchor["samples"] + [0.] * 24000 + [value / 32768 for value in pcm] + [0.] * 24000 + anchor["samples"]
        fixtures.append(dict(name=name, reference=f'{anchor["reference"]} {reply} {anchor["reference"]}',
                             samples=samples, context=context, maximum_errors=0))
    generator = random.Random(741)
    fixtures += [dict(name="silence", reference="", samples=[0.] * 48000, context="Бронегис, Геопэй", maximum_errors=0),
                 dict(name="noise", reference="", samples=[generator.uniform(-.03, .03) for _ in range(48000)],
                      context="Бронегис, Геопэй", maximum_errors=0)]
    recordings = fixtures + [dict(fixture, name=fixture["name"] + "-remote", track="remote") for fixture in fixtures]
    # Saved meetings rerun segmentation and use the entire first pass as context.
    # Exercise that entry point on the same PCM used by the live controls.
    batch_controls = {"opening-greeting", "vocabulary", "spoken-subtitle-credit", "spoken-outro"}
    batch_controls.update(name for name, spoken, *_ in replies
                          if spoken in {"All right.", "Exactly.", "Let's eat.", "Challenge them.", "Transformação."})
    return recordings + [dict(fixture, name=fixture["name"] + "-batch", live=False) for fixture in recordings
                         if fixture["name"].removesuffix("-remote") in batch_controls]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=pathlib.Path, default=pathlib.Path("build/Build/Products/Release/PisaTests.app/Contents/MacOS/PisaTests"))
    parser.add_argument("--corpus", type=pathlib.Path)
    parser.add_argument("--save-corpus", type=pathlib.Path)
    parser.add_argument("--output", type=pathlib.Path, required=True)
    parser.add_argument("--modes", nargs="+", default=["pipeline"])
    parser.add_argument("--maximum-wer", type=float, help="Fail when corpus WER exceeds this fraction")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="pisa-recognition-") as directory:
        fixtures = json.loads(args.corpus.read_text()) if args.corpus else synthetic_corpus(pathlib.Path(directory))
        if args.save_corpus:
            args.save_corpus.write_text(json.dumps(fixtures, ensure_ascii=False))
        payload = dict(fixtures=[{k: v for k, v in fixture.items() if k != "reference"} for fixture in fixtures], modes=args.modes)
        # A file keeps long fixture input away from the command line and avoids pipe deadlocks.
        request = pathlib.Path(directory) / "request.json"
        request.write_text(json.dumps(payload, ensure_ascii=False))
        with request.open("rb") as source, args.output.open("w") as output:
            result = subprocess.run([str(args.app.resolve()), "--recognition-quality-test"], stdin=source, stdout=output, stderr=subprocess.STDOUT)
        if result.returncode:
            print(args.output.read_text())
            raise SystemExit(result.returncode)
        references = {fixture["name"]: words(fixture["reference"]) for fixture in fixtures}
        raw_references = {fixture["name"]: fixture["reference"] for fixture in fixtures}
        limits = {fixture["name"]: fixture.get("maximum_errors") for fixture in fixtures}
        spellings = {fixture["name"]: fixture.get("required_spellings", []) for fixture in fixtures}
        forbidden_spellings = {fixture["name"]: fixture.get("forbidden_spellings", []) for fixture in fixtures}
        totals = {}
        term_totals = {}
        grammar_totals = {}
        seen = set()
        failed = False
        for line in args.output.read_text().splitlines():
            if not line.startswith("{"):
                continue
            row = json.loads(line)
            key = (row["name"], row["mode"])
            if key in seen:
                raise SystemExit("Duplicate benchmark result")
            seen.add(key)
            reference = references[row["name"]]
            errors = distance(reference, words(row["text"]))
            c_errors, c_len = char_distance(raw_references[row["name"]], row["text"])
            total = totals.setdefault(row["mode"], [0, 0, 0., 0, 0])
            total[0] += errors; total[1] += len(reference); total[2] += row["seconds"]
            total[3] += c_errors; total[4] += c_len
            print(f'{row["name"]:28} {row["mode"]:22} {errors}/{len(reference)} {row["text"]}')
            limit = limits[row["name"]]
            if row["mode"] == "pipeline" and limit is not None and errors > limit:
                print(f'FAILED {row["name"]}: expected at most {limit} word errors')
                failed = True
            if row["mode"] == "pipeline":
                t_stat = term_totals.setdefault(row["mode"], [0, 0, 0, 0])
                for spelling in spellings[row["name"]]:
                    t_stat[1] += 1
                    if re.search(r"(?<!\w)" + re.escape(spelling) + r"(?!\w)", row["text"]):
                        t_stat[0] += 1
                    else:
                        print(f'FAILED {row["name"]}: missing canonical spelling {spelling}')
                        failed = True
                for forbidden in forbidden_spellings[row["name"]]:
                    t_stat[3] += 1
                    if not re.search(r"(?<!\w)" + re.escape(forbidden) + r"(?!\w)", row["text"]):
                        t_stat[2] += 1
                    else:
                        print(f'FAILED {row["name"]}: unexpected forbidden spelling {forbidden}')
                        failed = True
                g_stat = grammar_totals.setdefault(row["mode"], [0, 0])
                if FOREIGN_CYRILLIC_LEAK.search(row["text"]):
                    g_stat[0] += 1
                if BRAND_APOSTROPHE_LEAK.search(row["text"]):
                    g_stat[1] += 1
                    print(f'FAILED {row["name"]}: apostrophe leak on non-abbreviation brand in {row["text"]}')
                    failed = True
        expected = {(fixture["name"], mode) for fixture in fixtures for mode in args.modes}
        if seen != expected:
            raise SystemExit("Missing benchmark results")
        for mode, (errors, count, seconds, c_errors, c_len) in totals.items():
            wer = errors / max(1, count)
            cer = c_errors / max(1, c_len)
            print(f"TOTAL {mode}: WER={wer:.2%} ({errors}/{count}), CER={cer:.2%} ({c_errors}/{c_len}), inference={seconds:.1f}s")
            if mode in term_totals:
                hit, req, clean, forb = term_totals[mode]
                recall = hit / max(1, req)
                neg_prec = clean / max(1, forb)
                print(f"TERMS {mode}: recall={recall:.2%} ({hit}/{req}), negative_control_precision={neg_prec:.2%} ({clean}/{forb})")
            if mode in grammar_totals:
                script_leaks, brand_leaks = grammar_totals[mode]
                print(f"GRAMMAR {mode}: script_anomalies={script_leaks}, apostrophe_brand_leaks={brand_leaks}")
            failed |= args.maximum_wer is not None and wer > args.maximum_wer
        if failed:
            raise SystemExit("Recognition word error threshold exceeded")


if __name__ == "__main__":
    main()
