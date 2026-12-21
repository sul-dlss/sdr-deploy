# frozen_string_literal: true

require 'time'

# Records the timing, exit status, and timestamped output of the commands run
# for one repository/environment deployment. Used inside a Parallel worker
# process: timings and any error go back to the parent in the deploy result,
# and the output is written to this deployment's own log file only if the
# deployment failed or full output is enabled.
class CommandLog
  Command = Struct.new(:command, :started_at, :duration, :exit_status, :signal)
  Error = Struct.new(:error_class, :message, :backtrace)

  def self.timestamp(time = Time.now)
    time.iso8601(3)
  end

  def self.monotonic_now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  attr_reader :path, :commands, :error

  # @param path [String, nil] where to write the output; nil when deploy logging is disabled
  def initialize(path:, full_output: false)
    @path = path
    @full_output = full_output
    @commands = []
    @lines = []
  end

  # @param command [Array<String>] the command and its arguments, as passed to Open3.popen2e
  def command_started(command)
    @current_command = command.join(' ')
    @current_started_at = Time.now
    @current_start = self.class.monotonic_now
    @lines << line("--- START #{@current_command}")
  end

  # @param output_line [String] one line of the running command's combined stdout/stderr
  def output(output_line)
    @lines << line(output_line.chomp)
  end

  # @param status [Process::Status, nil] nil if the command could not be run
  def command_finished(status)
    duration = (self.class.monotonic_now - @current_start).round(1)
    commands << Command.new(@current_command, self.class.timestamp(@current_started_at), duration,
                            status&.exitstatus, status&.termsig)
    @lines << line("--- END #{@current_command} (exit: #{exit_description(status)}, duration: #{duration}s)")
  end

  def record_error(exception)
    @error = Error.new(exception.class.name, exception.message, Array(exception.backtrace))
    @lines << line("--- ERROR #{exception.class}: #{exception.message}")
    error.backtrace.each { |backtrace_line| @lines << line("    #{backtrace_line}") }
  end

  # A logging failure is reported but not raised, so it can't turn into a crash of the whole deploy run.
  def write(failed:)
    return unless path && (failed || @full_output)

    File.open(path, 'w', 0o600) { |file| file.puts(@lines) }
  rescue SystemCallError => e
    warn "Unable to write deploy log #{path}: #{e.class}: #{e.message}"
  end

  private

  def line(text)
    "#{self.class.timestamp} #{text}"
  end

  def exit_description(status)
    return 'not run' unless status
    return "signal #{status.termsig}" if status.signaled?

    status.exitstatus.to_s
  end
end
