"""Manage reviewed Fedora COPR and signed Debian release packages over SSH."""
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from uuid import UUID

COPR_PROJECT='zvegelj/apps'
COPR_REPO='copr:copr.fedorainfracloud.org:zvegelj:apps'
LEGACY_COPR_PROJECT='zvegelj/ruwac'
LEGACY_COPR_REPO='copr:copr.fedorainfracloud.org:zvegelj:ruwac'
STRICT_COPR=['--repo='+COPR_REPO,'--setopt='+COPR_REPO+'.skip_if_unavailable=0']
FEDORA_REPOS={'fedora','updates','rawhide'}
FEDORA_BINARY = '/usr/bin/ruwac'
FEDORA_UPDATER = '/usr/libexec/ruwac/package-update'
FEDORA_RPM = re.compile(r'(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})-[0-9A-Za-z._+~]{1,80}')


def trusted_fedora_file(name):
    try:
        info = os.lstat(name)
        return stat.S_ISREG(info.st_mode) and info.st_uid == 0 and not info.st_mode & 0o022
    except OSError:
        return False


def installed_fedora_rpm():
    result = package_run(['/usr/bin/rpm', '-q', '--qf', '%{VERSION}-%{RELEASE}', 'ruwac'], 12)
    version = result.stdout.decode().strip() if result.returncode == 0 else ''
    return version if FEDORA_RPM.fullmatch(version) else None


def inspect_fedora_updater(existing):
    if (existing != FEDORA_BINARY or not distribution_install()
            or not all(trusted_fedora_file(path) for path in (FEDORA_BINARY, FEDORA_UPDATER))):
        return None
    version = installed_fedora_rpm()
    release = FEDORA_RPM.fullmatch(version or '')
    if not release or tuple(map(int, release.groups())) < (0, 6, 2):
        return None
    for path in (FEDORA_BINARY, FEDORA_UPDATER):
        owner = package_run(['/usr/bin/rpm', '-qf', '--qf', '%{NAME}', path], 12)
        if owner.returncode != 0 or owner.stdout != b'ruwac':
            return None
    repositories = package_run(['/usr/bin/dnf', '-q', 'repolist', '--enabled'], 30)
    if repositories.returncode != 0:
        return None
    enabled = {line.split()[0] for line in repositories.stdout.decode().splitlines() if line.strip()}
    if COPR_REPO not in enabled or LEGACY_COPR_REPO in enabled:
        return None
    return {'installed': version}


def run_reviewed_fedora_update(existing, review):
    if inspect_fedora_updater(existing) != review:
        raise RuntimeError('The installed Fedora package or its update route changed. Review the current packages again.')
    command = [FEDORA_UPDATER, '--manual']
    if os.geteuid():
        command = ['/usr/bin/sudo', '-n', '--'] + command
    result = subprocess.run(command, env={'PATH': '/usr/sbin:/usr/bin:/sbin:/bin'}, stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=360)
    if result.returncode != 0:
        raise RuntimeError('The Fedora updater did not confirm completion. Check the host packages before trying again.')
    installed = installed_fedora_rpm()
    if not installed:
        raise RuntimeError('Could not confirm the installed Fedora package. Check the host before trying again.')
    if installed == review['installed']:
        return {'status': 'RUWAC packages are current.', 'changed': False}
    return {'status': 'Updated RUWAC to ' + installed + '. Running terminals keep their engine.', 'changed': True}

def distribution_install():
    try:
        marker=Path('/usr/share/ruwac/rpm-installation.json')
        return marker.stat().st_size<=8192 and json.loads(marker.read_text()).get('kind')=='distribution'
    except (OSError,ValueError):return False

def default_binary():
    # Match all later RPC calls: the package takes precedence over a per-user copy.
    for candidate in (Path('/usr/bin/ruwac'),Path('/usr/local/bin/ruwac'),Path.home()/'.local/bin/ruwac'):
        if candidate.is_file() and os.access(candidate,os.X_OK):return str(candidate)
    return shutil.which('ruwac')

def fedora_copr_supported():
    if not shutil.which('dnf'):return False
    try:
        release=dict(line.split('=',1) for line in Path('/etc/os-release').read_text().splitlines() if '=' in line)
        version=release.get('VERSION_ID','').strip('"')
        arch=platform.machine()
        rawhide=any(release.get(key,'').strip('"').lower()=='rawhide'
                    for key in ('VERSION_ID','VERSION_CODENAME','VARIANT_ID'))
        if release.get('ID','').strip('"')!='fedora' or arch!='x86_64':return False
        if not rawhide and not re.fullmatch(r'[0-9]{1,3}',version):return False
        chroot='fedora-'+('rawhide' if rawhide else version)+'-'+arch
        url='https://download.copr.fedorainfracloud.org/results/'+COPR_PROJECT+'/'+chroot+'/repodata/repomd.xml'
        with urllib.request.urlopen(urllib.request.Request(url,method='HEAD'),timeout=8) as response:
            return response.status==200
    except urllib.error.HTTPError as error:
        if error.code==404:return False
        raise RuntimeError('COPR repository availability could not be checked; retry when online') from None
    except (OSError,ValueError):raise RuntimeError('COPR repository availability could not be checked; retry when online') from None

def package_run(args, timeout=120, *, env=None):
    return subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, timeout=timeout, env=env)

def require_package_success(args, message, timeout=120, *, env=None):
    result = package_run(args, timeout, env=env)
    if result.returncode:
        raise RuntimeError(message)
    return result

def copr_setup(existing):
    """Run after explicit approval, using the host's own passwordless sudo policy."""
    guidance='An administrator can run sudo dnf copr enable '+COPR_PROJECT+' and use DNF to install or upgrade RUWAC, then reconnect.'
    try:
        if not fedora_copr_supported():
            if distribution_install():return {'status':'Package-managed RUWAC retained; there is no supported shared COPR build.','changed':False}
            return None
        result=require_package_success(['dnf','-q','repolist','--enabled'],'Fedora repository query failed',30)
        enabled={line.split()[0] for line in result.stdout.decode().splitlines() if line.strip()}
        dependencies=sorted(FEDORA_REPOS & enabled)
        if not dependencies:raise RuntimeError('No supported Fedora dependency repository is enabled')
        sources=STRICT_COPR+['--repo='+name for name in dependencies]
        managed=distribution_install()
        legacy=LEGACY_COPR_REPO in enabled
        shared=COPR_REPO in enabled
        if not shared:
            if package_run(['dnf','copr','--help'],20).returncode:
                require_package_success(['sudo','-n','dnf','-y','install']+['--repo='+name for name in dependencies]+['dnf5-plugins'],
                                        'Installing the COPR plugin requires administrator authorization')
            require_package_success(['sudo','-n','dnf','-y','copr','enable',COPR_PROJECT],'Enabling the shared COPR requires administrator authorization')
        if not shared or legacy:
            require_package_success(['sudo','-n','dnf','config-manager','setopt',COPR_REPO+'.metadata_expire=300'],
                                    'Setting the shared COPR refresh interval requires administrator authorization')
        packages=['ruwac']
        if package_run(['rpm','-q','ruwac-desktop'],20).returncode==0:packages.append('ruwac-desktop')
        if managed:
            state=Path('/usr/lib/sysimage/libdnf5')
            protected=(state.is_dir() and not os.access(state,os.X_OK)) or ((state/'packages.toml').exists() and not os.access(state/'packages.toml',os.R_OK))
            prefix=['sudo','-n','dnf'] if protected else ['dnf']
            check=package_run(prefix+['-q','--refresh','check-upgrade']+STRICT_COPR+packages,60)
            if check.returncode==0:
                note='RUWAC is up to date from COPR '+COPR_PROJECT
                if legacy:note='No newer RUWAC package in '+COPR_PROJECT+'; the old repository remains enabled until migration succeeds.'
                return {'status':note,'changed':False}
            if check.returncode!=100:raise RuntimeError('Shared COPR update check failed')
            action='upgrade'
        else:
            action='upgrade' if package_run(['rpm','-q','ruwac'],20).returncode==0 else 'install'
        require_package_success(['sudo','-n','dnf','-y','--refresh',action]+sources+packages,
                                'Installing or upgrading the shared COPR package requires administrator authorization or failed')
        if not distribution_install():
            require_package_success(['sudo','-n','dnf','-y','--refresh','reinstall']+sources+packages,'COPR reinstall failed')
            if not distribution_install():raise RuntimeError('COPR package ownership could not be verified')
        note='RUWAC installed/updated from COPR '+COPR_PROJECT
        if legacy:
            try:
                require_package_success(['sudo','-n','dnf','copr','disable',LEGACY_COPR_PROJECT],'Disabling the old repository requires administrator authorization')
            except (OSError,ValueError,RuntimeError,subprocess.TimeoutExpired):
                note+='; ask the administrator to disable the old '+LEGACY_COPR_PROJECT+' repository'
        return {'status':note,'changed':True}
    except (OSError,ValueError,subprocess.TimeoutExpired,RuntimeError) as error:
        if existing:return {'status':'COPR update pending. '+str(error)+'. '+guidance,'changed':False}
        raise RuntimeError('Install RUWAC from COPR first. '+str(error)+'. '+guidance) from None


DEBIAN_RELEASES = {('debian', '12'), ('debian', '13'), ('ubuntu', '22.04'), ('ubuntu', '24.04')}
RELEASE_REPO = 'w3fans/RUWAC'
RELEASE_API = 'https://api.github.com/repos/' + RELEASE_REPO
RELEASE_DOWNLOAD = 'https://github.com/' + RELEASE_REPO + '/releases/download/'
RELEASE_WORKFLOW = RELEASE_REPO + '/.github/workflows/release.yml'
RELEASE_TAG = re.compile(r'v(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})')
COMMIT = re.compile(r'[0-9a-f]{40}')
DIGEST = re.compile(r'[0-9a-f]{64}')


class ReleaseRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, response, code, message, headers, new_url):
        start = urllib.parse.urlsplit(request.full_url)
        target = urllib.parse.urlsplit(new_url)
        allowed_hosts = {'github.com', 'release-assets.githubusercontent.com', 'objects.githubusercontent.com'}
        if (start.hostname not in allowed_hosts or target.hostname not in allowed_hosts or target.scheme != 'https'
                or target.username or target.password or target.port not in (None, 443)):
            raise RuntimeError('Unexpected URL for a RUWAC release asset.')
        return super().redirect_request(request, response, code, message, headers, new_url)


def release_bytes(url, limit):
    opener = urllib.request.build_opener(ReleaseRedirect())
    request = urllib.request.Request(url, headers={'User-Agent': 'RUWAC-package-review',
                                                   'Accept': 'application/vnd.github+json' if url.startswith(RELEASE_API) else '*/*'})
    with opener.open(request, timeout=16) as response:
        data = response.read(limit + 1)
    if len(data) > limit:
        raise RuntimeError('The RUWAC release response exceeds its size limit.')
    return data


def api_object(relative):
    result = json.loads(release_bytes(RELEASE_API + relative, 512 * 1024))
    if not isinstance(result, dict):
        raise RuntimeError('Unexpected GitHub release response.')
    return result


def debian_qualified():
    if platform.system() != 'Linux' or platform.machine() != 'x86_64':
        return False
    try:
        values = dict(line.split('=', 1) for line in Path('/etc/os-release').read_text().splitlines() if '=' in line)
        return (values.get('ID', '').strip('"'), values.get('VERSION_ID', '').strip('"')) in DEBIAN_RELEASES
    except (OSError, ValueError):
        return False


def debian_requirements():
    if not all(Path('/usr/bin', name).is_file() for name in ('apt-get', 'dpkg', 'dpkg-query', 'dpkg-deb')):
        return 'APT and dpkg are required for verified Debian package installation.'
    if os.geteuid() and not Path('/usr/bin/sudo').is_file():
        return 'The SSH account needs APT administrator access through passwordless sudo.'
    if not shutil.which('gh'):
        return 'GitHub CLI with attestation verification is required on this host.'
    return None


def installed_debian_version():
    result = package_run(['/usr/bin/dpkg-query', '--show', '--showformat=${Status}\n${Version}\n', 'ruwac'], 12)
    if result.returncode == 1:
        return None
    if result.returncode:
        raise RuntimeError('Could not inspect the installed RUWAC Debian package.')
    lines = result.stdout.decode().splitlines()
    if lines and lines[0] in ('deinstall ok config-files', 'purge ok not-installed'):
        return None
    if len(lines) != 2 or lines[0] != 'install ok installed':
        raise RuntimeError('Complete the host’s pending RUWAC package operation before retrying.')
    if not re.fullmatch(r'[0-9][0-9A-Za-z.+:~\-]{0,99}', lines[1]):
        raise RuntimeError('The installed RUWAC package version could not be verified.')
    return lines[1]


def release_commit(tag):
    ref = api_object('/git/ref/tags/' + tag)
    if ref.get('ref') != 'refs/tags/' + tag:
        raise RuntimeError('GitHub returned an unrelated RUWAC release tag.')
    target = ref.get('object') or {}
    if target.get('type') == 'tag' and COMMIT.fullmatch(target.get('sha') or ''):
        annotated = api_object('/git/tags/' + target['sha'])
        if annotated.get('sha') != target['sha'] or annotated.get('tag') != tag:
            raise RuntimeError('GitHub returned an unrelated annotated RUWAC tag.')
        target = annotated.get('object') or {}
    if target.get('type') != 'commit' or not COMMIT.fullmatch(target.get('sha') or ''):
        raise RuntimeError('Could not verify the exact RUWAC release commit.')
    return target['sha']


def latest_debian_release():
    release = api_object('/releases/latest')
    tag = release.get('tag_name') or ''
    if not RELEASE_TAG.fullmatch(tag) or release.get('draft') is not False or release.get('prerelease') is not False:
        raise RuntimeError('GitHub did not report a stable RUWAC release.')
    package = 'ruwac_' + tag[1:] + '-1_amd64.deb'
    expected_sizes = {package: 32 * 1024 * 1024, package + '.sha256': 1_024, package + '.sigstore.json': 256 * 1024}
    assets = {}
    for name, limit in expected_sizes.items():
        matches = [asset for asset in release.get('assets', []) if isinstance(asset, dict) and asset.get('name') == name]
        if len(matches) != 1:
            raise RuntimeError('The stable RUWAC release lacks the Debian package or its verification assets.')
        asset = matches[0]
        url = RELEASE_DOWNLOAD + tag + '/' + name
        digest = asset.get('digest') or ''
        if (asset.get('browser_download_url') != url or asset.get('state') != 'uploaded'
                or not isinstance(asset.get('size'), int) or not 0 < asset['size'] <= limit
                or not digest.startswith('sha256:') or not DIGEST.fullmatch(digest[7:])):
            raise RuntimeError('Invalid metadata for a RUWAC Debian release asset.')
        assets[name] = (url, asset['size'], digest[7:])
    review = dict(tag=tag, commit=release_commit(tag), digest=assets[package][2])
    return review, package, assets


def verify_package_provenance(archive, bundle, review, directory):
    verifier = shutil.which('gh')
    if not verifier:
        raise RuntimeError('GitHub CLI with attestation verification is required on this host.')
    configuration = directory / 'verifier-config'
    configuration.mkdir(mode=0o700)
    env = {key: value for key, value in os.environ.items()
           if key not in {'GH_TOKEN', 'GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN', 'GITHUB_ENTERPRISE_TOKEN',
                          'GH_HOST', 'GH_REPO', 'GH_DEBUG'}}
    env.update(GH_CONFIG_DIR=str(configuration), GH_PROMPT_DISABLED='1')
    require_package_success([verifier, 'attestation', 'verify', str(archive), '--bundle', str(bundle),
                             '--repo', RELEASE_REPO, '--signer-workflow', RELEASE_WORKFLOW, '--source-ref',
                             'refs/tags/' + review['tag'], '--source-digest', review['commit'], '--deny-self-hosted-runners'],
                            'The Debian package failed GitHub provenance verification.', 65, env=env)


def debian_package_operation(operation, reviewed, current):
    prerequisite = debian_requirements()
    if prerequisite:
        if operation != 'inspect':
            raise RuntimeError(prerequisite)
        return dict(supported=False, installed=current is not None, managed=False, reason=prerequisite)
    installed = installed_debian_version()
    if installed and current != '/usr/bin/ruwac':
        raise RuntimeError('The installed Debian package does not match the selected RUWAC executable. Check the host before continuing.')
    if current and not installed:
        explanation = 'An unmanaged RUWAC executable is active. Review its installation on the host before changing packages.'
        if operation != 'inspect':
            raise RuntimeError(explanation)
        return dict(supported=False, installed=True, managed=False, reason=explanation)
    if operation != 'inspect' and (operation == 'install') == (installed is not None):
        raise RuntimeError('The installed RUWAC package changed. Check again before continuing.')
    approval, name, assets = latest_debian_release()
    if operation == 'inspect':
        return dict(supported=True, installed=installed is not None, managed=installed is not None, debian=approval)
    if reviewed != approval:
        raise RuntimeError('The published RUWAC package changed. Review the current release before installing it.')
    expected_version = approval['tag'][1:] + '-1'
    if installed == expected_version:
        return dict(status='The verified RUWAC Debian package version is already installed.', changed=False)
    if installed and package_run(['/usr/bin/dpkg', '--compare-versions', installed, 'gt', expected_version], 12).returncode == 0:
        raise RuntimeError('A newer RUWAC package is already installed. No downgrade was performed.')
    with tempfile.TemporaryDirectory(prefix='ruwac-debian-') as scratch:
        directory = Path(scratch)
        for filename, (url, size, digest) in assets.items():
            data = release_bytes(url, size)
            if len(data) != size or hashlib.sha256(data).hexdigest() != digest:
                raise RuntimeError('A RUWAC release asset failed its GitHub checksum.')
            (directory / filename).write_bytes(data)
        checksum = (directory / (name + '.sha256')).read_text().strip().split()
        if checksum != [approval['digest'], name] and checksum != [approval['digest'], '*' + name]:
            raise RuntimeError('The published Debian checksum does not match the reviewed package.')
        archive = directory / name
        verify_package_provenance(archive, directory / (name + '.sigstore.json'), approval, directory)
        for field, expected in (('Package', 'ruwac'), ('Version', expected_version), ('Architecture', 'amd64')):
            actual = require_package_success(['/usr/bin/dpkg-deb', '--field', str(archive), field],
                                             'Could not verify Debian package metadata.', 12).stdout.decode().strip()
            if actual != expected:
                raise RuntimeError('The Debian package metadata differs from the reviewed release.')
        if installed_debian_version() != installed or default_binary() != current:
            raise RuntimeError('The host’s RUWAC installation changed during review. Check again before continuing.')
        sudo = ['/usr/bin/sudo', '-n', '--'] if os.geteuid() else []
        options = ['--only-upgrade'] if installed is not None else []
        require_package_success(sudo + ['/usr/bin/apt-get', '-y', '--no-install-recommends', *options, 'install', str(archive)],
                                'APT could not install the verified package under this SSH account.', 160)
        if installed_debian_version() != expected_version:
            raise RuntimeError('Could not confirm the installed RUWAC Debian package version. Check the host before trying again.')
    return dict(status='Installed verified RUWAC Debian package ' + expected_version + '.', changed=True)


def package_operation(operation, reviewed=None, fedora=None):
    current = default_binary()
    if fedora is not None:
        if operation != 'maintain' or not fedora_copr_supported():
            raise RuntimeError('The host no longer supports the reviewed Fedora package operation.')
        return run_reviewed_fedora_update(current, fedora)
    if debian_qualified():
        return debian_package_operation(operation, reviewed, current)
    if reviewed is not None:
        raise RuntimeError('The host no longer supports the reviewed Debian delivery.')
    if operation == "inspect":
        supported = fedora_copr_supported()
        status = dict(supported=supported, installed=current is not None, managed=distribution_install())
        if supported and status['managed']:
            update = inspect_fedora_updater(current)
            if update is not None:
                status['fedora'] = update
        return status
    if not fedora_copr_supported():
        raise RuntimeError("The shared Fedora COPR does not support this machine.")
    if operation == "install" and current:
        raise RuntimeError("RUWAC is already installed. Review maintenance instead.")
    if operation == "maintain" and not current:
        raise RuntimeError("No current RUWAC installation was found. Review installation instead.")
    outcome = copr_setup(current)
    if not outcome:
        raise RuntimeError("The shared Fedora COPR does not support this machine.")
    return outcome


def main():
    wire = sys.stdin.buffer.read(2049)
    if len(wire) > 2048:
        raise ValueError("Request exceeds its size limit")
    request = json.loads(wire)
    if not isinstance(request, dict) or set(request) not in ({"id", "operation"}, {"id", "operation", "debian"}, {"id", "operation", "fedora"}) or str(UUID(request["id"])) != request["id"]:
        raise ValueError("Invalid package request")
    operation = request["operation"]
    if operation not in {"inspect", "install", "maintain"}:
        raise ValueError("Invalid package operation")
    reviewed = request.get("debian")
    if reviewed is not None:
        if (operation == "inspect" or not isinstance(reviewed, dict) or set(reviewed) != {"tag", "commit", "digest"}
                or not all(isinstance(value, str) for value in reviewed.values())
                or not RELEASE_TAG.fullmatch(reviewed["tag"]) or not COMMIT.fullmatch(reviewed["commit"])
                or not DIGEST.fullmatch(reviewed["digest"])):
            raise ValueError("Invalid Debian review")
    fedora = request.get("fedora")
    if "fedora" in request:
        if (operation != "maintain" or not isinstance(fedora, dict) or set(fedora) != {"installed"}
                or not isinstance(fedora["installed"], str) or not FEDORA_RPM.fullmatch(fedora["installed"])):
            raise ValueError("Invalid Fedora review")
    response = dict(id=request["id"])
    try:
        response["result"] = package_operation(operation, reviewed, fedora)
    except RuntimeError as error:
        response["issue"] = str(error)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        response["issue"] = "Could not verify the package operation. Check the host before continuing."
    print(json.dumps(response, ensure_ascii=True))


if __name__ == "__main__":
    main()
