"""Compare app, project, accepted fixture bytes and the exact auxiliary test code."""
import re
import subprocess

def tree(rev, scripts=()):
    assert re.fullmatch('[a-f0-9]{40}|HEAD',rev)
    files=['DokaFree','Tests','project.yml','UITests/coffee.png','UITests/landscape.jpg',
           'UITests/night.jpg','UITests/portrait.png','UITests/standing.jpg']
    files.extend('Scripts/'+p for p in scripts)
    return subprocess.check_output(['git','rev-parse',*[rev+':'+p for p in files]],text=True).splitlines()

def same_app(commit,app,scripts=()):
    # The standalone suite doesn't run DokaFreeUITests.swift. Record the
    # actual source revision and compare all called code and sample assets.
    assert tree(commit,scripts)==tree(app,scripts)==tree('HEAD',scripts)
    diff=subprocess.check_output(['git','diff','--name-only',commit,app,'--',
        'DokaFree','Tests','UITests','project.yml'],text=True).splitlines()
    assert not set(diff)-{'UITests/DokaFreeUITests.swift'},diff
