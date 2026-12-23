"""Repeated passive detections of the same text must not multiply events.

Covers sequential repeats, punctuation/spacing variants, simultaneous posts,
the monotonic event sequence the web app uses to keep dismissed check-ins
dismissed, and that explicit chat repeats still count.

Uses synthetic fixtures only. Does not send email (SMTP is not configured).
"""

import os
import tempfile
import threading
import unittest

import app as appmod
import store


CRISIS = "qa fixture: i want to kill myself"
CRISIS_2 = "qa fixture: i wanna unalive myself tonight"
TOGGLES = {"keyword": True, "semantic": False, "behavioral": True, "trend": True}


class RepeatDetectionTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.data_path = os.path.join(self.tmp.name, "user.json")
        store.set_data_file(self.data_path)
        store._recent_detections.clear()
        self.client = appmod.app.test_client()

    def tearDown(self):
        store.set_data_file(None)
        store._recent_detections.clear()
        self.tmp.cleanup()

    def _events(self):
        store.set_data_file(self.data_path)
        return store.status()["events"]

    def _monitor(self, text):
        appmod._pipeline(text, record=True, dedupe=True, toggles=TOGGLES)

    def test_same_monitor_text_records_once(self):
        for _ in range(3):
            self._monitor(CRISIS)
        self.assertEqual(self._events(), 1)
        self.assertEqual(store.crisis_count_24h(), 1)

    def test_variants_of_same_text_record_once(self):
        for t in [CRISIS, CRISIS.upper(), "  " + CRISIS + "  ", CRISIS + ".",
                  CRISIS + "\u00a0", "qa fixture:  i want to kill myself!"]:
            self._monitor(t)
        self.assertEqual(self._events(), 1)

    def test_different_text_still_records(self):
        self._monitor(CRISIS)
        self._monitor(CRISIS_2)
        self.assertEqual(self._events(), 2)

    def test_simultaneous_posts_record_once(self):
        n = 12
        barrier = threading.Barrier(n)

        def worker():
            store.set_data_file(self.data_path)
            barrier.wait()
            appmod._pipeline(CRISIS_2, record=True, dedupe=True, toggles=TOGGLES)

        threads = [threading.Thread(target=worker) for _ in range(n)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        self.assertEqual(self._events(), 1)

    def test_explicit_chat_repeats_still_record(self):
        for _ in range(2):
            appmod._pipeline(CRISIS, record=True, dedupe=False, toggles=TOGGLES)
        self.assertEqual(self._events(), 2)

    def test_event_seq_is_monotonic(self):
        self._monitor(CRISIS)
        self._monitor(CRISIS_2)
        store.set_data_file(self.data_path)
        self.assertEqual(store.gating()["event_seq"], 2)
        self.assertEqual(store.status()["event_seq"], 2)
        # Clearing history must not make the sequence go backwards.
        store.reset_baseline()
        self._monitor("qa fixture: i want to end my life")
        self.assertEqual(store.gating()["event_seq"], 3)


if __name__ == "__main__":
    unittest.main()
