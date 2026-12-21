# frozen_string_literal: true

require 'fileutils'

# Records timing and error information for one deploy run in its own directory
# under Settings.deploy_log.location (see README "Deploy logs"). Only the parent
# process writes run.log; each Parallel worker writes its own deployment's
# output through a CommandLog.
class DeployLog # rubocop:disable Metrics/ClassLength
  def self.open(environment:, options:, repos:, &)
    new(environment:, options:, repos:).run(&)
  end

  attr_reader :environment, :options, :repos, :dir

  def initialize(environment:, options:, repos:)
    @environment = environment
    @options = options
    @repos = repos
    @repo_starts = {}
    @results = []
    # Absolute, because workers write their logs from inside each repository's directory
    @dir = File.expand_path(
      File.join(Settings.deploy_log.location, "deploy-#{environment}-#{Time.now.strftime('%Y-%m-%dT%H-%M-%S')}")
    )
  end

  def enabled?
    !!Settings.deploy_log.enabled
  end

  # Yields this log, then records how the run ended (re-raising any exception).
  def run
    start_run
    result = yield self
    finish_run('succeeded')
    result
  rescue Exception => e # rubocop:disable Lint/RescueException -- record why the run ended, then re-raise
    finish_run(final_status_for(e), e)
    raise
  end

  def phase(name)
    logger.info('Phase started', phase: name)
    start = CommandLog.monotonic_now
    outcome = 'raised'
    result = yield
    outcome = 'completed'
    result
  ensure
    logger.info('Phase finished', phase: name, outcome:, duration: seconds(elapsed_since(start)))
  end

  # Called from Parallel's start hook (in the parent process).
  def repo_started(repo)
    @repo_starts[repo.name] = CommandLog.monotonic_now
    logger.info('Repo started', repo: repo.name)
  end

  # Called from Parallel's finish hook (in the parent process).
  def repo_finished(repo, results)
    results.each { |result| log_result(result) }
    @results.concat(results)
    logger.info('Repo finished', repo: repo.name, status: status_for(results.all?(&:status)),
                                 duration: seconds(elapsed_since(@repo_starts[repo.name])))
  end

  # Called inside a Parallel worker process, so it must not write to run.log.
  def command_log_for(repo:, environment:)
    path = File.join(dir, "#{repo.name.gsub('/', '__')}-#{environment}.log") if enabled?
    CommandLog.new(path:, full_output: Settings.deploy_log.full_output)
  end

  private

  def start_run
    @run_start = CommandLog.monotonic_now
    return unless enabled?

    FileUtils.mkdir_p(dir, mode: 0o700)
    puts "Deploy log: #{dir}"
    logger.info('Run started', environment:, tag: options[:tag], options: options.to_h,
                               repos: repos.map(&:name), sdr_deploy_commit:)
  end

  def finish_run(status, exception = nil)
    log_error('Run ended with an exception', exception) if exception
    log_summary
    logger.info('Run finished', status:, duration: seconds(elapsed_since(@run_start)))
    return unless enabled?

    run_log_file.close
    puts "Deploy log: #{dir}"
  end

  def final_status_for(exception)
    case exception
    when Thor::Error then 'failed'
    when SystemExit then 'aborted'
    when Interrupt then 'interrupted'
    else 'crashed'
    end
  end

  def log_result(result)
    result.commands.each { |command| log_command(result, command) }
    log_result_error(result) if result.error
    logger.public_send(result.status ? :info : :error, 'Deployment finished',
                       repo: result.repo, env: result.env, status: status_for(result.status),
                       duration: seconds(result.duration))
  end

  def log_command(result, command)
    logger.info('Command finished', repo: result.repo, env: result.env, command: command.command,
                                    started_at: command.started_at, duration: seconds(command.duration),
                                    exit_status: command.exit_status, signal: command.signal)
  end

  def log_result_error(result)
    logger.error('Deployment raised an exception', repo: result.repo, env: result.env,
                                                   error: "#{result.error.error_class}: #{result.error.message}",
                                                   backtrace: result.error.backtrace.join(' <- '))
  end

  def log_summary
    @results.sort_by { |result| -result.duration }.each do |result|
      logger.info('Summary', repo: result.repo, env: result.env, status: status_for(result.status),
                             duration: seconds(result.duration))
    end
  end

  def log_error(message, exception)
    logger.error(message, error: "#{exception.class}: #{exception.message}",
                          backtrace: Array(exception.backtrace).join(' <- '))
  end

  def status_for(success)
    success ? 'succeeded' : 'failed'
  end

  # Formatted as a string: TTY::Logger's text formatter renders 1.0 as "1."
  def seconds(duration)
    format('%.1fs', duration)
  end

  def elapsed_since(start)
    (CommandLog.monotonic_now - start).round(1)
  end

  def sdr_deploy_commit
    output, status = Open3.capture2('git', 'rev-parse', '--short', 'HEAD', chdir: __dir__, err: File::NULL)
    status.success? ? output.strip : 'unknown'
  end

  def run_log_file
    @run_log_file ||= File.open(File.join(dir, 'run.log'), 'a', 0o600).tap { |file| file.sync = true }
  end

  def logger
    @logger ||= TTY::Logger.new do |config|
      enabled? ? configure_run_log(config) : config.handlers = [:null]
    end
  end

  def configure_run_log(config)
    config.handlers = [:stream]
    config.output = run_log_file
    config.metadata = [:time]
    config.time_format = '%Y-%m-%dT%H:%M:%S.%L%:z'
    config.max_bytes = 2**16
  end
end
