import datetime, os, sys, unittest
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../scripts"))
from depot import TABLES, a_supprimer, evaluer
J = datetime.datetime(2028, 3, 1, 4)
d = lambda n, h="03-07-00": (J - datetime.timedelta(days=n)).strftime("%Y-%m-%dT") + h
f = lambda **k: {"taille": 100, "lignes": 1000, "tables": {t: 100 for t in TABLES}} | k
class R(unittest.TestCase):
    def test_moins_de_7(self): self.assertEqual(a_supprimer([(d(n * 50), "valide") for n in range(6)], J), [])
    def test_400_jours(self):
        c = [(d(n), "valide") for n in range(400)]; g = {x for x, _ in c} - set(a_supprimer(c, J))
        self.assertTrue({d(n) for n in range(30)} <= g); self.assertEqual(len({x[:7] for x in g}), 12); self.assertLessEqual(len(g), 42)
    def test_meme_jour(self):
        c = [(d(n), "valide") for n in range(10)] + [(d(0, f"0{h}-00-00"), "valide") for h in range(4, 10)]
        self.assertTrue({d(n) for n in range(1, 10)} <= {x for x, _ in c} - set(a_supprimer(c, J)))
    def test_suspectes(self):
        v = [(d(n), "valide") for n in range(8)]
        self.assertEqual(a_supprimer(v + [(d(20), "suspecte"), (d(40), "suspecte"), (d(2), "incomplete"), (d(9), "incomplete")], J), sorted([d(40), d(9)]))
    def test_evaluer(self):
        self.assertEqual(evaluer(f(), [f()]), ""); self.assertTrue(evaluer(f(taille=0), []))
        for n, mal in ((0, True), (79, True), (81, False)): self.assertEqual(bool(evaluer(f(tables=f()["tables"] | {"public.messages": n}), [f()])), mal)
        self.assertTrue(evaluer(f(taille=40), [f()])); self.assertTrue(evaluer(f(tables={}), []))
unittest.main()
