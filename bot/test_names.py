"""!name's words (dwp #213): whose name, and the name as it's written.

    python3 -m unittest bot/test_names.py
"""

import unittest

from common import name_args


class NameArgsTest(unittest.TestCase):
    def test_a_name_is_the_senders_own_as_written(self):
        # Its first word being a rider's username doesn't make it theirs.
        self.assertEqual(name_args(" Dustin Sallings "), (None, "Dustin Sallings"))
        self.assertEqual(name_args("dustin SALLINGS"), (None, "dustin SALLINGS"))

    def test_someone_elses_takes_a_colon(self):
        self.assertEqual(name_args("Walter: Walter W"), ("walter", "Walter W"))
        self.assertEqual(name_args("walter:"), ("walter", ""))
        self.assertEqual(name_args("walter: none"), ("walter", "none"))

    def test_nothing_shows_it(self):
        self.assertEqual(name_args(""), (None, ""))

    def test_a_colon_later_in_a_name_is_part_of_it(self):
        self.assertEqual(name_args("Dr. Walter: Esq"), (None, "Dr. Walter: Esq"))


if __name__ == "__main__":
    unittest.main()
