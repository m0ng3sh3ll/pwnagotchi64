import logging
import os
import subprocess
import tempfile

import pwnagotchi.plugins as plugins


class AircrackOnly(plugins.Plugin):
    __author__ = 'pwnagotchi [at] rossmarks [dot] uk (adapted for hcxpcapngtool)'
    __version__ = '1.1.0'
    __license__ = 'GPL3'
    __description__ = 'Confirms pcap contains handshake/PMKID using hcxpcapngtool and deletes it otherwise'

    def __init__(self):
        pass

    def on_loaded(self):
        logging.info('[aircrackonly] plugin loaded (hcxpcapngtool validator)')

    @staticmethod
    def _contains_crackable(filename):
        """Return True if hcxpcapngtool finds WPA*01/WPA*02, False if none,
        None if the file could not be checked safely."""
        tmp_fd, tmp_path = tempfile.mkstemp(prefix='aircrackonly-', suffix='.22000')
        os.close(tmp_fd)
        try:
            proc = subprocess.run(
                ['/usr/bin/hcxpcapngtool', '-o', tmp_path, filename],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=20,
            )
            if proc.returncode != 0:
                return None
            with open(tmp_path, 'r', encoding='utf-8', errors='ignore') as fp:
                for line in fp:
                    if line.startswith(('WPA*01*', 'WPA*02*')):
                        return True
            return False
        except Exception as e:
            logging.debug('[aircrackonly] hcxpcapngtool check failed for %s: %s', filename, e)
            return None
        finally:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass

    def on_handshake(self, agent, filename, access_point, client_station):
        # Only touch files owned by the handshake directory.
        if not filename or not os.path.isfile(filename):
            return
        result = self._contains_crackable(filename)
        if result is None:
            logging.warning('[aircrackonly] keeping %s: could not validate it', filename)
            return
        if not result:
            try:
                os.remove(filename)
                logging.warning('[aircrackonly] removed pcap without handshake/PMKID: %s', filename)
            except OSError as e:
                logging.error('[aircrackonly] could not remove %s: %s', filename, e)
