"""Exercise the actual stdio boundary without changing a user's library."""
import json
import os
from contextlib import closing
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import sys

binary = Path(os.environ.get("CARDSTOCK_MCP_BINARY", Path(__file__).resolve().parents[1] / "Kit/.build/debug/cardstock-mcp"))
size = int(sys.argv[1]) if len(sys.argv) > 1 else 1000
with tempfile.TemporaryDirectory() as path:
    env = {**os.environ, "CARDSTOCK_DB": path + "/Library.sqlite"}

    def start(*args):
        return subprocess.Popen([binary, *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)

    def request(method, **params):
        child.stdin.write(json.dumps(dict(jsonrpc="2.0", method=method, id=5, params=params)) + "\n")
        child.stdin.flush()
        response = json.loads(child.stdout.readline())
        assert response["id"] == 5, response
        return response["result"]

    def call(tool, **args):
        result = request("tools/call", name=tool, arguments=args)
        assert not result["isError"], result
        return json.loads(result["content"][0]["text"])

    def rejected(tool, **args):
        result = request("tools/call", name=tool, arguments=args)
        assert result["isError"], result

    child = start()
    assert request("initialize", protocolVersion="2025-11-25")["protocolVersion"] == "2025-11-25"
    child.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
    tools = {tool["name"]: tool["inputSchema"]["properties"] for tool in request("tools/list")["tools"]}
    tool_names = set(tools)
    assert len(tool_names) == 20
    assert {"propose_card_edits", "review_proposal", "apply_proposal", "record_quiz_result"} <= tool_names
    for properties in (tools["add_cards"]["cards"]["items"]["properties"], tools["update_card"],
                       tools["propose_card_edits"]["changes"]["items"]["properties"]):
        assert properties["wrong_answers"]["type"] == "array"
        assert properties["answer_explanation"]["maxLength"] == 2000
        reasons = properties["wrong_answer_explanations"]
        assert reasons["maxProperties"] == 12 and reasons["additionalProperties"]["maxLength"] == 2000
    deck = call("create_deck", name="Question bank", question_bank=True, color="sky", icon="atom",
                front_language="fr-FR", back_language="en-US")["deck_id"]
    cover = call("list_decks")["decks"][0]
    assert (cover["color"], cover["icon"]) == ("sky", "atom")
    assert (cover["front_language"], cover["back_language"]) == ("fr-FR", "en-US")
    assert call("update_deck", deck_id=deck, color="citrus")["icon"] == "atom"
    assert call("update_deck", deck_id=deck, icon="book")["color"] == "citrus"
    assert request("tools/call", name="update_deck", arguments=dict(deck_id=deck,icon="invalid"))["isError"]
    assert request("tools/call", name="update_deck", arguments=dict(deck_id=deck,front_language="French!"))["isError"]
    call("update_deck", deck_id=deck, front_language="auto")
    cover = call("list_decks")["decks"][0]
    assert (cover["front_language"], cover["back_language"]) == ("auto", "en-US")
    for i in range(0, size, 50):
        call("add_cards", deck_id=deck, cards=[dict(front=f"Q{n}", back=f"A{n}") for n in range(i, min(i+50,size))])
    status = call("list_decks", banks_only=True)["decks"][0]
    assert status["new"] == size and status["due"] == 0 and status["count"] == size
    assert not call("random_questions", deck_id=deck, due_only=True)["cards"]
    sample = call("random_questions", deck_id=deck)["cards"]
    assert len(sample) == 1 and "back" not in sample[0]
    cid = sample[0]["card_id"]
    again = call("random_questions", deck_id=deck, count=10, exclude_ids=[cid])["cards"]
    assert len(set(x["card_id"] for x in again) - {cid}) == 10
    assert call("get_card", card_id=cid)["back"] == "A" + sample[0]["front"][1:]
    assert call("get_card", card_id=cid)["next_due"] is None and sample[0]["due"] is False
    assert call("category_progress", deck_id=deck, written=True)["mode"] == "Written"
    assert request("tools/call", name="category_progress", arguments=dict(deck_id=deck,quizzes=True,written=True))["isError"]
    call("record_review", card_id=cid, grade="good")
    call("categorize_cards", deck_id=deck, card_ids=[cid], category="Key Dates")
    report = call("category_progress", deck_id=deck)
    assert report["categories"][0]["category"] == "Key Dates"
    assert report["categories"][0]["rate"] == 1
    assert call("random_questions", deck_id=deck, category="Key Dates")["cards"][0]["card_id"] == cid
    linked = again[0]["card_id"]
    call("update_card", card_id=cid, back="Revised 1", wrong_answers=["Option 1", "Option 2"], related_card_ids=[linked])
    assert call("get_card", card_id=linked)["related_card_ids"] == [cid]
    test = call("random_questions", deck_id=deck, category="Key Dates", multiple_choice=True)["cards"][0]
    assert set(test["choices"]) == {"Revised 1", "Option 1", "Option 2", "A" + again[0]["front"][1:]}
    assert "back" not in test
    assert call("get_card", card_id=cid)["reviews"] == 1
    assert request("tools/call", name="random_questions", arguments=dict(deck_id=deck, count=1000))["isError"]
    assert request("tools/call", name="add_cards", arguments=dict(deck_id=deck, cards=[dict(front="ok",back="ok"),dict(front="",back="bad")]))["isError"]
    assert call("list_decks")["decks"][0]["count"] == size

    # Inspect the large bank without handing the host all of its questions.
    audit = call("audit_deck", deck_id=deck, limit=1)
    assert audit["cards_scanned"] == size and len(audit["issues"]) <= 1
    guide = call("compare_study_guide", deck_id=deck, topics=["Q1", "Q2 gravity", "mechanics"])
    assert [topic["status"] for topic in guide["topics"]] == ["matched", "partial", "missing"]
    assert guide["possible_gaps"] == 2
    assert len(json.dumps(guide)) < 1000
    assert call("study_insights", deck_id=deck)["exam"] is None

    # Proposal previews, consent, conflict handling, and a subsequent new deck.
    group = call("create_deck", name="Europe")["deck_id"]
    created = call("propose_cards_from_notes", deck_id=group, sections=[
        dict(source="Geography, slide 2", category="Capitals",
             text="France: Paris\nItaly: Rome\nSpain: Madrid\nSomething else"),
        dict(source="Textbook p. 3", text="The capital of Germany is Berlin.", blank_terms=["Berlin"])
    ])
    assert created["total"] == 4 and not created["all_previewed"] and created["skipped_lines"] == 1
    assert created["changes"][0]["fields"]["source"]["after"] == "Geography, slide 2"
    token = created["proposal_id"]
    assert not call("list_cards", deck_id=group)["cards"]
    rejected("apply_proposal", proposal_id=token, confirmed=True)
    last = call("review_proposal", proposal_id=token, offset=created["next_offset"])
    assert last["all_previewed"] and last["changes"][0]["fields"]["front"]["after"] == "The capital of Germany is […]."
    rejected("apply_proposal", proposal_id=token, confirmed=False)
    saved = call("apply_proposal", proposal_id=token, confirmed=True)
    rejected("apply_proposal", proposal_id=token, confirmed=True)
    france, italy, spain, germany = saved["card_ids"]
    assert call("get_card", card_id=germany)["source"] == "Textbook p. 3"
    assert call("study_insights", deck_id=group, set="blanks")["card_ids"] == [germany]

    proposal = call("propose_card_edits", deck_id=group, changes=[
        dict(card_id=italy, source="Geography, slide 4"), dict(card_id=spain, hints=["Starts with M"])
    ])
    assert proposal["changes"][0]["fields"]["source"]["before"] == "Geography, slide 2"
    call("update_card", card_id=spain, hints=["Letter M"], source="Workbook p. 6")
    rejected("apply_proposal", proposal_id=proposal["proposal_id"], confirmed=True)
    assert call("get_card", card_id=italy)["source"] == "Geography, slide 2"
    assert call("get_card", card_id=spain)["hints"] == ["Letter M"]
    rejected("propose_card_edits", deck_id=group, changes=[dict(card_id=cid, back="Wrong deck")])
    rejected("propose_card_edits", deck_id=group, changes=[dict(front="Incomplete")])
    rejected("propose_cards_from_notes", deck_id=group, sections=[dict(source="Page 7", text="Only prose.")])
    rejected("propose_card_edits", deck_id=group, changes=[dict(front="Q", back="x" * 8200)])
    plan = call("propose_card_edits", deck_id=group, changes=[
        dict(card_id=italy, hints=["A city on the Tiber"]), dict(front="Austria", back="Vienna", source="Ch. 4")
    ])
    assert call("get_card", card_id=italy)["hints"] == []
    call("apply_proposal", proposal_id=plan["proposal_id"], confirmed=True)
    assert call("get_card", card_id=italy)["hints"] == ["A city on the Tiber"]
    prompt = call("get_card", card_id=italy, prompt_only=True)
    assert "back" not in prompt and "source" not in prompt and prompt["hints"] == []
    first_hint = call("get_card", card_id=italy, hint_count=1)
    assert first_hint["hints"] == ["A city on the Tiber"] and "back" not in first_hint
    assisted = call("check_answer", card_id=italy, response="Rome", hints_used=1, allow_model=False)
    assert assisted["assisted"] and assisted["verdict"] == "correct"
    recorded = call("record_quiz_result", check_id=assisted["check_id"], correct=True, confirmed=True)
    assert recorded["assisted"] and not recorded["correct"]
    rejected("check_answer", card_id=italy, response="Rome", hints_used=2)
    new_card = call("add_cards", deck_id=group, cards=[
        dict(front="France", back="Paris", source="Study guide", hints=["Check slide 2"])
    ])["card_ids"][0]
    assert call("get_card", card_id=new_card)["hints"] == ["Check slide 2"]
    assert call("audit_deck", deck_id=group)["issue_counts"]["duplicate"] == 1
    call("update_card", card_id=new_card, front="United Kingdom", back="London", hints=[], source="")
    assert call("get_card", card_id=new_card)["source"] == ""

    # Check, then separately record. No answer leaks, typed text or schedule changes.
    for i in range(2):
        check = call("check_answer", card_id=france, response="Rome", multiple_choice=True, confidence="certain")
        assert check["verdict"] == "missed" and not check["recorded"]
        assert "Paris" not in json.dumps(check) and "Rome" not in json.dumps(check)
        rejected("record_quiz_result", check_id=check["check_id"], correct=False, confirmed=False)
        result = call("record_quiz_result", check_id=check["check_id"], correct=False, confirmed=True)
        assert result["recorded"] and result["mode"] == "quiz"
        rejected("record_quiz_result", check_id=check["check_id"], correct=False, confirmed=True)
    pairs = call("study_insights", deck_id=group, set="confusions")
    assert pairs["count"] == 1 and pairs["pairs"][0]["count"] == 2
    assert call("study_insights", deck_id=group)["confidence"]["certain"] == {"attempts": 2, "correct": 0}
    assert call("study_insights", deck_id=group, set="frequent_misses")["card_ids"] == [france]
    check = call("check_answer", card_id=france, response="Paris", allow_model=False)
    assert check["verdict"] == "correct" and check["mode"] == "written"
    assert call("record_quiz_result", check_id=check["check_id"], correct=True, confirmed=True)["recorded"]
    assert any(c["correct"] == 1 for c in call("category_progress", deck_id=group, written=True)["categories"])
    assert call("get_card", card_id=france)["next_due"] is None
    stale = call("check_answer", card_id=italy, response="Rome", allow_model=False)
    call("update_card", card_id=italy, category="Geography")
    rejected("record_quiz_result", check_id=stale["check_id"], correct=True, confirmed=True)

    # Author explanations without disclosing them in draws, hints or ordinary checks.
    feedback_deck = call("create_deck", name="Explanations")["deck_id"]
    reason = "Paris has been the seat of the French government."
    reasons = {"Rome": "Rome is in Italy.", "Berlin": "Berlin is in Germany."}
    annotated = call("add_cards", deck_id=feedback_deck, cards=[
        dict(front="Capital of France?", back="Paris", wrong_answers=[" Rome ", "Berlin"],
             answer_explanation=f" {reason} ", wrong_answer_explanations=reasons, hints=["On the Seine"])
    ])["card_ids"][0]
    call("update_card", card_id=annotated, source="Atlas, p. 14")
    original = call("get_card", card_id=annotated)
    assert original["wrong_answers"] == ["Rome", "Berlin"] and original["answer_explanation"] == reason
    assert original["wrong_answer_explanations"] == reasons
    for patch in [
        dict(answer_explanation=x) for x in [None, True, 123, [], "x" * 2001]
    ] + [
        dict(wrong_answer_explanations=x) for x in [
            None, False, [], "Rome", {"": ""}, {"rome": "case"}, {" Rome ": "padding"},
            {"Paris": "correct"}, {"Unknown": "unlisted"}, {"Rome": 17}, {"Rome": None},
            {"Rome": {}}, {"Rome": "x" * 2001}, {str(i): "too many" for i in range(13)},
        ]
    ] + [dict(wrong_answers=["Madrid"], wrong_answer_explanations={"Rome": "removed"})]:
        rejected("update_card", card_id=annotated, **patch)
        rejected("propose_card_edits", deck_id=feedback_deck, changes=[dict(card_id=annotated, **patch)])
    rejected("add_cards", deck_id=feedback_deck, cards=[
        dict(front="Valid", back="First"), dict(front="Oops", back="Second", wrong_answer_explanations={"No": "Why"})
    ])
    assert call("get_card", card_id=annotated) == original
    assert len(call("list_cards", deck_id=feedback_deck)["cards"]) == 1
    draw = call("random_questions", deck_id=feedback_deck, multiple_choice=True)["cards"][0]
    assert set(draw["choices"]) == {"Paris", "Rome", "Berlin"}
    check = call("check_answer", card_id=annotated, response="Rome", multiple_choice=True)
    for hidden in (draw, call("list_cards", deck_id=feedback_deck), call("get_card", card_id=annotated, prompt_only=True),
                   call("get_card", card_id=annotated, hint_count=1), check):
        assert all(text not in json.dumps(hidden) for text in ["explanation", reason, *reasons.values()])
    recorded = call("record_quiz_result", check_id=check["check_id"], correct=False, confirmed=True)
    assert recorded["answer_explanation"] == reason and recorded["wrong_answer_explanation"] == reasons["Rome"]
    assert reasons["Berlin"] not in json.dumps(recorded)
    rejected("check_answer", card_id=annotated, response="  ", include_explanations=True)
    rejected("check_answer", card_id=annotated, response="Rome", include_explanations=1)
    for response in ["Paris", " Berlin ", "berlin", "Other"]:
        score = call("check_answer", card_id=annotated, response=response, multiple_choice=True, include_explanations=True)
        assert score["answer_explanation"] == reason and "wrong_answer_explanations" not in score
        assert score.get("wrong_answer_explanation") == reasons.get(response.strip())

    # Changes are complete before/after diffs. Reordering retains reasons, removal drops stale ones.
    call("update_card", card_id=annotated, wrong_answers=["Berlin", "Rome"])
    assert call("get_card", card_id=annotated)["wrong_answer_explanations"] == reasons
    plan = call("propose_card_edits", deck_id=feedback_deck, changes=[
        dict(card_id=annotated, answer_explanation="", wrong_answers=["Rome"]),
        dict(front="Capital of Italy?", back="Rome", wrong_answers=["Paris"], answer_explanation=reasons["Rome"],
             wrong_answer_explanations={"Paris": reason})
    ])
    changes, addition = [change["fields"] for change in plan["changes"]]
    assert changes["answer_explanation"] == {"before": reason, "after": ""}
    assert changes["wrong_answer_explanations"] == {"before": reasons, "after": {"Rome": reasons["Rome"]}}
    assert addition["wrong_answer_explanations"] == {"after": {"Paris": reason}}
    assert call("get_card", card_id=annotated)["answer_explanation"] == reason
    new_id = call("apply_proposal", proposal_id=plan["proposal_id"], confirmed=True)["card_ids"][1]
    rejected("record_quiz_result", check_id=score["check_id"], correct=False, confirmed=True)
    assert call("get_card", card_id=annotated)["answer_explanation"] == ""
    call("update_card", card_id=annotated, wrong_answer_explanations={})
    assert call("get_card", card_id=annotated)["wrong_answer_explanations"] == {}
    maximal = {f"option {i}": "x" * 2000 for i in range(12)}
    call("update_card", card_id=annotated, answer_explanation="y" * 2000,
         wrong_answers=list(maximal), wrong_answer_explanations=maximal)
    assert call("get_card", card_id=annotated)["wrong_answer_explanations"] == maximal
    assert len(json.dumps(call("list_cards", deck_id=feedback_deck, include_answers=True))) < 1000
    bounded = call("check_answer", card_id=annotated, response="option 1", multiple_choice=True, include_explanations=True)
    assert 4000 <= len(json.dumps(bounded)) < 4500
    rejected("propose_card_edits", deck_id=feedback_deck, changes=[dict(card_id=annotated, wrong_answer_explanations={})])

    # Seed app-only editor metadata in this temporary library. The stored
    # example deliberately differs from every possible generated problem.
    physics = call("create_deck", name="Physics")["deck_id"]
    formula, diagram, audio = call("add_cards", deck_id=physics, cards=[
        dict(front="Saved example", back="999 m/s", hints=["Double the speed"], category="Speed",
             answer_explanation="For the saved example only"),
        dict(front="Identify the hidden label", back="Gravity", category="Visual"),
        dict(front="Temporary prompt", back="Friction", category="Audio")
    ])["card_ids"]
    with closing(sqlite3.connect(env["CARDSTOCK_DB"])) as db, db:
        def fixture(card_id, **fields):
            payload = db.execute("SELECT payload FROM objects WHERE kind='card' AND id=?", (card_id,)).fetchone()[0]
            data = json.loads(payload)
            data.update(fields)
            db.execute("UPDATE objects SET revision=hex(randomblob(16)),payload=? WHERE kind='card' AND id=?",
                       (json.dumps(data).encode(), card_id))
        fixture(formula, formula=dict(prompt="Double {{x}} m/s.", expression="2*x",
                                     variables=[dict(name="x", minimum=5, maximum=50, step=1)],
                                     unit="m/s", tolerancePercent=1, absoluteTolerance=0))
        fixture(diagram, frontImage="diagram", backImage="diagram",
                occlusion=dict(x=0.2, y=0.3, width=0.1, height=0.1))
        fixture(audio, front="", frontAudio="recording")

    assert call("get_card", card_id=formula)["stored_example"]
    draw = call("random_questions", deck_id=physics, category="Speed", multiple_choice=True)["cards"][0]
    assert draw["has_formula"] and draw["mode"] == "written" and draw["front"].startswith("Double ")
    assert not ({"choices", "back", "explanation", "tolerance"} & draw.keys())
    draw_id = draw["draw_id"]
    speed = 2 * int(draw["front"].split()[1])
    fresh = call("get_card", card_id=formula, prompt_only=True)
    assert fresh["draw_id"] != draw_id and "back" not in fresh
    hint = call("get_card", card_id=formula, draw_id=draw_id, hint_count=1)
    assert hint["hints"] == ["Double the speed"] and hint["front"] == draw["front"]
    assert "back" not in hint and "explanation" not in hint
    rejected("get_card", card_id=formula, hint_count=1)
    rejected("get_card", card_id=france, draw_id=draw_id)
    rejected("check_answer", card_id=formula, response="999 m/s", allow_model=False)
    rejected("check_answer", card_id=formula, draw_id=draw_id, response="999 m/s", multiple_choice=True)
    rejected("check_answer", card_id=france, draw_id=draw_id, response="Paris", allow_model=False)
    for answer, verdict in [(f"{speed * 3.6:g} km/h", "correct"), (f"{speed * 1.009:g} m/s", "correct"),
                            (f"{speed * 1.02:g} m/s", "missed"), (f"{speed} m", "missed"),
                            ("999 m/s", "missed"), ("Private test response", "missed")]:
        score = call("check_answer", card_id=formula, draw_id=draw_id, response=answer, allow_model=False)
        assert score["verdict"] == verdict and score["mode"] == "written" and not score["recorded"]
        assert "back" not in score and "explanation" not in score and answer not in json.dumps(score)
    assert call("record_quiz_result", check_id=score["check_id"], correct=False, confirmed=True)["recorded"]
    with closing(sqlite3.connect(env["CARDSTOCK_DB"])) as db:
        payloads = db.execute("SELECT payload FROM objects WHERE kind='written' AND parent=?", (physics,)).fetchall()
        assert len(payloads) == 1 and b"Private test response" not in payloads[0][0]
    reveal = call("get_card", card_id=formula, draw_id=draw_id)
    assert "answer_explanation" not in reveal
    assert reveal["front"] == draw["front"] and reveal["back"] == f"{speed} m/s"
    assert reveal["unit"] == "m/s" and reveal["tolerance"] == speed * 0.01 and reveal["explanation"]
    inline = call("random_questions", deck_id=physics, category="Speed", include_answers=True)["cards"][0]
    assert inline["back"] == call("get_card", card_id=formula, draw_id=inline["draw_id"])["back"]
    pending = call("check_answer", card_id=formula, draw_id=draw_id, response=f"{speed} m/s", allow_model=False)
    rejected("update_card", card_id=formula, front="Unrelated")
    call("update_card", card_id=formula, source="Physics worksheet")
    rejected("get_card", card_id=formula, draw_id=draw_id)
    rejected("check_answer", card_id=formula, draw_id=draw_id, response=f"{speed} m/s", allow_model=False)
    rejected("record_quiz_result", check_id=pending["check_id"], correct=True, confirmed=True)
    old = call("get_card", card_id=formula, prompt_only=True)["draw_id"]
    for _ in range(100):
        latest = call("get_card", card_id=formula, prompt_only=True)["draw_id"]
    rejected("get_card", card_id=formula, draw_id=old)
    for card_id, category in [(diagram, "Visual"), (audio, "Audio")]:
        visual = call("random_questions", deck_id=physics, category=category, multiple_choice=True)["cards"][0]
        assert visual["requires_cardstock"] and "choices" not in visual and "back" not in visual
        assert call("get_card", card_id=card_id, prompt_only=True)["requires_cardstock"]
        rejected("check_answer", card_id=card_id, response="Guess", allow_model=False)
    child.stdin.close()
    assert child.wait() == 0
    child = start("--read-only")
    reads = request("tools/list")["tools"]
    assert len(reads) == 9 and all(t["annotations"]["readOnlyHint"] for t in reads)
    assert request("tools/call", name="create_deck", arguments={"name":"No"})["isError"]
    assert call("get_card", card_id=cid)["back"] == "Revised 1"
    readonly_feedback = call("check_answer", card_id=new_id, response="Paris", allow_model=False, include_explanations=True)
    assert readonly_feedback["wrong_answer_explanation"] == reason and "check_id" not in readonly_feedback
    assert readonly_feedback["answer_explanation"] == reasons["Rome"]
    readonly_check = call("check_answer", card_id=france, response="Paris", allow_model=False)
    assert readonly_check["verdict"] == "correct" and "check_id" not in readonly_check
    rejected("get_card", card_id=formula, draw_id=latest)
    read_draw = call("get_card", card_id=formula, prompt_only=True)["draw_id"]
    solution = call("get_card", card_id=formula, draw_id=read_draw)["back"]
    checked = call("check_answer", card_id=formula, draw_id=read_draw, response=solution, allow_model=False)
    assert checked["verdict"] == "correct" and "check_id" not in checked
    rejected("record_quiz_result", check_id="none", correct=True, confirmed=True)
    rejected("apply_proposal", proposal_id=token, confirmed=True)
    rejected("propose_card_edits", deck_id=deck, changes=[dict(front="No", back="No")])
    assert call("audit_deck", deck_id=group)["cards_scanned"] == 6
    child.stdin.close()
    assert child.wait() == 0
    print(f"Passed stdio checks on {size:,} cards. Default sample {len(json.dumps(sample))} bytes.")
