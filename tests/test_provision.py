"""Credential validation and ACL generation tests without system mutations."""
import copy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from scripts.provision import build_acl, validate_credentials


class ProvisionTests(unittest.TestCase):
    def setUp(self):
        self.credentials = {
            'dashboard': {'username': 'dashboard', 'password': 'test-viewer'},
            'nodes': {'garage': {'username': 'node_garage', 'password': 'test-node'}},
        }

    def test_short_user_chosen_password_is_accepted(self):
        self.credentials['nodes']['garage']['password'] = 'abc'
        validate_credentials(self.credentials)

    def test_invalid_passwords_cannot_inject_records(self):
        for password in ('', 'x\nadmin:password', 'x\rsecret', 'x\x00y', 'a' * 257, None):
            with self.subTest(password_type=type(password).__name__):
                self.credentials['nodes']['garage']['password'] = password
                with self.assertRaises(ValueError):
                    validate_credentials(self.credentials)

    def test_invalid_account_names_are_rejected(self):
        for username in ('dashboard', 'node_garage\nuser other', 'node_office', ''):
            self.credentials['nodes']['garage']['username'] = username
            with self.assertRaises(ValueError):
                validate_credentials(self.credentials)

    def test_invalid_rooms_are_rejected(self):
        account = self.credentials['nodes']['garage']
        for room in ('garage/#', '+', 'garage\nuser admin', 'UPPER', 'a' * 49):
            self.credentials['nodes'] = {room: account}
            with self.assertRaises(ValueError):
                validate_credentials(self.credentials)

    def test_acl_contains_no_password_and_only_authorized_streams(self):
        acl = build_acl(self.credentials)
        self.assertNotIn('test-viewer', acl)
        self.assertNotIn('test-node', acl)
        viewer, node = acl.split('user node_garage')
        self.assertNotIn('topic write', viewer)
        self.assertNotIn('settings', viewer)
        self.assertIn('topic write espresense/devices/+/garage', node)
        self.assertIn('topic deny espresense/rooms/garage/known_irks', node)
        self.assertIn('topic readwrite espresense/settings/+/config', node)
        self.assertNotIn('topic read espresense/devices', node)

    def test_credential_schema_is_explicit(self):
        for value in ([], {}, {'nodes': {}}, {'dashboard': {}, 'nodes': {}},
                      dict(self.credentials, unexpected='value')):
            with self.assertRaises(ValueError):
                validate_credentials(value)
        value = copy.deepcopy(self.credentials)
        value['dashboard']['username'] = 'admin'
        with self.assertRaises(ValueError):
            validate_credentials(value)


if __name__ == '__main__':
    unittest.main()
