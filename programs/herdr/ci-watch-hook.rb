require 'json'
require 'open3'
require 'shellwords'
require 'uri'

ALL_ZERO_SHA = /\A0{40}(0{24})?\z/
SCP_LIKE = %r{\A(?:[^@/:]+@)?(?<alias>[^/:]+):(?<path>.+)\z}m
URL_WITH_SCHEME = %r{\A[a-z][a-z0-9+.-]*://}i

# External commands run under coreutils timeout so a hung ssh or herdr cannot stall `git push`.
def capture(*cmd)
  Open3.capture3('timeout', '5', *cmd, stdin_data: '')
end

def ssh_hostname(host_alias)
  # A leading dash would be read by ssh as an option (e.g. -oProxyCommand=...).
  return if host_alias.start_with?('-')

  out, _err, status = capture('ssh', '-G', host_alias)
  out[/^hostname\s+(\S+)/i, 1] if status.success?
end

Remote = Data.define(:host, :project) do
  def self.parse(url)
    if URL_WITH_SCHEME.match?(url)
      uri = URI.parse(url)
      case uri.scheme.downcase
      when 'http', 'https'
        host = uri.host
        host = "#{host}:#{uri.port}" if host && uri.port != uri.default_port
        build(host, uri.path)
      when 'ssh'
        build(uri.host && ssh_hostname(uri.host), uri.path)
      end
    elsif (m = SCP_LIKE.match(url))
      build(ssh_hostname(m[:alias]), m[:path])
    end
  rescue URI::InvalidURIError
    nil
  end

  def self.build(host, path)
    project = path.to_s.gsub(%r{\A/+|/+\z}, '').delete_suffix('.git')
    new(host:, project:) unless host.to_s.empty? || project.empty?
  end
  private_class_method :build
end

Push = Data.define(:branch, :sha) do
  def self.parse_all(text)
    text.each_line.filter_map do |line|
      _lref, lsha, rref = line.split
      next unless lsha && rref&.start_with?('refs/heads/') && !ALL_ZERO_SHA.match?(lsha)

      new(branch: rref.delete_prefix('refs/heads/'), sha: lsha)
    end
  end
end

Agent = Data.define(:pane_id, :workspace_id, :cwd)

def claude_agents
  out, _err, status = capture('herdr', 'agent', 'list')
  # herdr not running is a normal state for a push made outside it; the watcher then notifies.
  return [] unless status.success?

  JSON.parse(out).dig('result', 'agents').to_a.select { |a| a['agent'] == 'claude' }.map do |a|
    Agent.new(pane_id: a['pane_id'], workspace_id: a['workspace_id'], cwd: a['cwd'])
  end
end

def toplevel_of(dir)
  out, _err, status = Open3.capture3('git', '-C', dir, 'rev-parse', '--show-toplevel')
  out.chomp if status.success?
end

def single_claude_pane_for_repo(repo)
  agents = claude_agents.select { |a| toplevel_of(a.cwd) == repo }
  workspace = ENV.fetch('HERDR_WORKSPACE_ID', '')
  narrowed = agents.select { |a| a.workspace_id == workspace } unless workspace.empty?
  agents = narrowed if narrowed && !narrowed.empty?
  agents.first.pane_id if agents.size == 1
end

def glab_host_configured?(host)
  out, _err, status = capture('glab', 'config', 'get', 'api_host', '--host', host)
  status.success? && !out.strip.empty?
end

def gh_host_authenticated?(host)
  _out, _err, status = capture('gh', 'auth', 'status', '--hostname', host)
  status.success?
end

# nil for a host neither CLI is set up for: pushing there must stay silent.
def forge_of(host)
  return 'gitlab' if glab_host_configured?(host)

  'github' if gh_host_authenticated?(host)
end

# Without CI config the watcher would wait out PIPELINE_TIMEOUT for runs that never come.
CI_CONFIG_PATHS = {
  'gitlab' => ['.gitlab-ci.yml'],
  'github' => ['.github/workflows']
}.freeze

def ci_configured?(forge, sha)
  CI_CONFIG_PATHS.fetch(forge).any? do |path|
    out, _err, status = Open3.capture3('git', 'ls-tree', '--name-only', sha, '--', path)
    status.success? && !out.empty?
  end
end

def unit_name(toplevel, branch)
  out, err, status = Open3.capture3('systemd-escape', "#{toplevel}:#{branch}")
  raise "systemd-escape failed: #{err.strip}" unless status.success?

  "ci-watch-#{out.chomp}"
end

def launch(forge, remote, push, toplevel, pane, dry_run)
  unit = unit_name(toplevel, push.branch)
  cmd = ['systemd-run', '--user', '--collect', '--quiet', "--unit=#{unit}",
         "--description=ci-watch #{forge} #{remote.project} #{push.branch}", '-p', 'RuntimeMaxSec=5h',
         '-p', 'NotifyAccess=main']
  socket = ENV.fetch('HERDR_SOCKET_PATH', '')
  cmd << "--setenv=HERDR_SOCKET_PATH=#{socket}" unless socket.empty?
  cmd.push('--', ENV.fetch('CI_WATCH_WATCHER'), forge, remote.host, remote.project, push.branch, push.sha, pane.to_s, toplevel)

  if dry_run
    puts "forge=#{forge} host=#{remote.host} project=#{remote.project} branch=#{push.branch} pane=#{pane || '<none>'}"
    puts cmd.shelljoin
    return
  end

  # Replace a still-running watcher for the same repo and branch.
  capture('systemctl', '--user', 'stop', "#{unit}.service")
  capture('systemctl', '--user', 'reset-failed', "#{unit}.service")
  _out, err, status = capture(*cmd)
  raise "systemd-run failed for #{push.branch}: #{err.strip}" unless status.success?

  target = pane ? "pane #{pane}" : 'herdr の通知'
  warn "ci-watch: #{push.branch} @ #{push.sha[0, 8]} の #{forge} CI 監視を開始しました (失敗時の連絡先: #{target})"
  warn "ci-watch: ログ: journalctl --user -u #{"#{unit}.service".shellescape}"
end

def main
  dry_run = ENV['CI_WATCH_DRY_RUN'] == '1'
  stdin = $stdin.read
  remote = Remote.parse(ARGV[1].to_s)
  forge = remote && forge_of(remote.host) or return

  pushes = Push.parse_all(stdin)
  return if pushes.empty?

  toplevel = toplevel_of('.') or raise 'not inside a git work tree'
  pane = single_claude_pane_for_repo(toplevel)
  pushes.each do |push|
    unless ci_configured?(forge, push.sha)
      puts "skip: no #{forge} CI config in #{push.branch} @ #{push.sha[0, 8]}" if dry_run
      next
    end
    launch(forge, remote, push, toplevel, pane, dry_run)
  rescue StandardError => e
    warn "ci-watch: #{e.message}"
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    main
  rescue StandardError => e
    warn "ci-watch: #{e.message}"
  end
  exit 0
end
