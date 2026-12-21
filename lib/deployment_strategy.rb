# frozen_string_literal: true

# Base class and factory for repository-specific deployment behavior.
class DeploymentStrategy
  class CommandFailed < StandardError; end

  def self.for(repo:, target: nil)
    strategy = repo.deployment_strategy || 'capistrano'

    case strategy.to_s
    when 'capistrano'
      DeploymentStrategies::Capistrano.new(repo:, target:)
    when 'kamal'
      DeploymentStrategies::Kamal.new(repo:, target:)
    else
      raise ArgumentError, "Unknown deployment strategy '#{strategy}' for #{repo.name}"
    end
  end

  attr_reader :repo, :repo_dir, :target

  def initialize(repo:, target:)
    @repo = repo
    @repo_dir = File.expand_path(RepoUpdater.new(repo:).repo_dir)
    @target = target
  end

  # override in subclasses to perform preflight checks before deployment
  def self.preflight!; end

  private

  # @param command_log [CommandLog, nil] records timing, exit status, and output when given
  def capture_command(*command, command_env: {}, command_log: nil)
    command_log&.command_started(command)
    status, output = popen_capture(command, command_env, command_log)
    [status.success?, output]
  ensure
    command_log&.command_finished(status)
  end

  # @return [Array(Process::Status, String)] exit status and combined stdout/stderr
  def popen_capture(command, command_env, command_log)
    output = []
    Open3.popen2e(command_env, *command) do |stdin, combined_output, wait_thread|
      stdin.close
      combined_output.each_line do |line|
        output << line
        command_log&.output(line)
      end
      [wait_thread.value, output.join]
    end
  end

  def run_command(*command, command_log: nil)
    status, output = capture_command(*command, command_log:)
    return output if status

    raise CommandFailed, "Command failed: #{command.join(' ')}\n#{output}"
  end
end
