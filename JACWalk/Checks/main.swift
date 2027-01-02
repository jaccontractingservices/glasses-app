import Foundation
func check(_ ok: Bool, _ what: String) { if !ok { print("FAILED: \(what)"); exit(1) } }
var n = NoteLogic()
check(n.hear("So how long have you lived here") == .init() && n.draft.isEmpty, "client talk is dropped")
var r = n.hear("great. Note, master bedroom is 14 by 16")
check(r.started && !r.photo && n.draft == "master bedroom is 14 by 16" && n.mode == .note, "note \(n.draft)")
_ = n.hear("walls in Alabaster"); check(n.draft == "master bedroom is 14 by 16. walls in Alabaster", "pause keeps going \(n.draft)")
check(n.take().hasSuffix("Alabaster") && n.mode == .waiting && n.draft.isEmpty, "take")
r = n.hear("Note take a picture."); check(r.photo && n.draft.isEmpty, "photo \(n.draft)"); _ = n.take()
r = n.hear("Note"); check(r.started && n.mode == .note, "note alone"); _ = n.hear("two closets"); check(n.draft == "two closets", "after note alone"); _ = n.take()
r = n.hear("Notes on. Kitchen backsplash is 10 feet by 18 inches"); check(n.mode == .on && n.draft == "Kitchen backsplash is 10 feet by 18 inches", "notes on \(n.draft)")
_ = n.take(); check(n.mode == .on, "stays on"); r = n.hear("add baseboards, notes off. And where are you from")
check(n.mode == .waiting && r.finished && n.draft == "add baseboards", "notes off \(n.draft)"); _ = n.take()
r = n.hear("Note, water stain here, take a picture, needs repair"); check(r.photo && n.draft.contains("water stain here") && n.draft.contains("needs repair"), "mixed \(n.draft)"); _ = n.take()
check(n.hear("I noticed that").started == false, "noticed is not note")
for t in ["Okay, I think I have everything I need", "I think that's everything I need", "ok I think we have everything we need", "I got everything I need", "alright I think that's everything", "I have all the information I need", "okay I think I've got everything I need.", "I think we're all set", "That should be everything", "I think I have all I need here", "we've got everything we need", "I have pretty much everything I need", "I think that's it", "I think that’s everything"] { check(NoteLogic.saysDone(t), "done: \(t)") }
for t in ["do you have everything you need", "we want everything painted white", "I think it's all tile in here", "everything needs to be painted", "I need all the closets done", "I think that's all tile", "all we need is paint", "that's it over there by the wall", "I think we need everything painted", "we have everything in the garage"] { check(!NoteLogic.saysDone(t), "not done: \(t)") }
print("Note checks passed")
