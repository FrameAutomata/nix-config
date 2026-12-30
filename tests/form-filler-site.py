"""Millhand's form filler for the practice employer: the real program, with a site at names
and an address of the test network instead of *.localhost (which Chromium sends to 127.0.0.1)."""
import sys
from dataclasses import replace

from pipeline import form_runner

SITE = replace(form_runner.GREENHOUSE, name="practice",
               page=r"http://jobs\.globex\.test:8000/[^/]+/jobs/(\d+)",
               submit=r"http://boards\.globex\.test:8000/send/jobs/{id}",
               hosts=("*.globex.test",), refuse=("my.globex.test",),
               uploads=("files.globex.test/upload",), checks=("check.globex.test/recaptcha/*",))

if __name__ == "__main__":
    if "--no-sandbox" in sys.argv:                   # what the test has to be able to notice
        options = form_runner.launch_options
        form_runner.launch_options = lambda site: options(site) | {"chromium_sandbox": False}
    form_runner.line_buffer_stdout()
    sys.exit(form_runner.main(sites=(SITE,)))
