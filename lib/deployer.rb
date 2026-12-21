# frozen_string_literal: true

require 'English'

# Service class for deploying
class Deployer # rubocop:disable Metrics/ClassLength
  Result = Struct.new(:repo, :env, :status, :output, :duration, :commands, :error)

  def self.deploy(environment:, repos:, tag: nil, before_command: nil, deploy_log: nil)
    new(environment:, repos:, tag:, before_command:, deploy_log:).deploy_all
  end

  attr_reader :environment, :progress_bar, :repos, :tag, :before_command, :deploy_log

  def initialize(environment:, repos:, tag: nil, before_command: nil, deploy_log: nil)
    @before_command = before_command
    @deploy_log = deploy_log
    @environment = environment
    @repos = repos
    @progress_bar = TTY::ProgressBar.new(
      'Deploying [:bar] (:current/:total, Elapsed: :elapsed, ETA: :eta)',
      bar_format: :box,
      total: @repos.count
    )
    @tag = tag
    ensure_tag_present_in_all_repos! if tag
  end

  def deploy_all # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
    render_markdown('***')
    render_markdown("# Deploying the following repositories to #{environment} (#{tag || 'default branch'})")
    render_markdown(repos.map { |repo| "* #{repo.name}" }.join("\n"))

    phase('confirmation and preflight') do
      prompt_user_for_branch_confirmation!
      prompt_user_for_approval_confirmation!
      preflight_deployment_strategies!
    end

    progress_bar.start

    results = phase('deploy') do
      Parallel.map(
        repos,
        in_processes: Settings.num_parallel_processes,
        start: ->(repo, _i) { deploy_log&.repo_started(repo) },
        finish: lambda do |repo, _i, result_array|
          deploy_log&.repo_finished(repo, result_array)
          result_array.each do |result|
            progress_bar.log(log_result(result:))
          end
          progress_bar.advance
          next unless Settings.progress_file.enabled

          filename = File.join(Settings.progress_file.location, "#{File.basename(repo.name)}-deploy.log")
          status = result_array.all?(&:status) ? 'succeeded' : 'failed'
          File.write(filename, "#{Time.now} : #{repo.name} deploy #{status}")
        end
      ) do |repo|
        strategy = strategy_for(repo)
        within_project_dir(repo:, environment:) do |env|
          # 2025-12-01 commented out after audit was removed from dlss-capistrano pending dev planning discussion
          # auditor.audit(repo: repo.name)
          deploy_repo(strategy:, repo:, env:)
        end
      end.flatten
    end

    # 2025-12-01 commented out after audit was removed from dlss-capistrano pending dev planning discussion
    # auditor.report

    failed_results = results.reject(&:status)
    failed_results.each do |result|
      puts "Output from failed deployment of #{result.repo} (#{result.env}):\n#{result.output}"
    end

    render_markdown('***')
    if failed_results.any?
      render_markdown("**#{failed_results.count} deployment(s) to #{environment} failed**")
      render_markdown("**Failed repositories:**\n#{failed_results.map do |result|
        "* #{result.repo} (#{result.env})"
      end.join("\n")}")
    end

    render_markdown("**Deployments to #{environment} complete**")
    render_markdown("[Check service status](#{status_url})")
    raise Thor::Error, 'One or more deployments failed' if failed_results.any?
  end

  def ensure_tag_present_in_all_repos!
    return if repos_missing_tag.empty?

    raise "Aborting: git tag '#{tag}' is missing in these repos: #{repos_missing_tag.join(', ')}"
  end

  private

  # Runs inside a Parallel worker process.
  def deploy_repo(strategy:, repo:, env:)
    command_log = deploy_log&.command_log_for(repo:, environment: env)
    start = CommandLog.monotonic_now
    status, output = strategy.deploy(environment: env, before_command:, command_log:)
    Result.new(repo.name, env, status, output, (CommandLog.monotonic_now - start).round(1),
               command_log&.commands || [], command_log&.error)
  ensure
    command_log&.write(failed: !status)
  end

  def phase(name, &)
    return yield unless deploy_log

    deploy_log.phase(name, &)
  end

  def log_result(result:)
    stream = StringIO.new
    result_logger = logger(stream:)
    if result.status
      result_logger.success 'Deployed successfully', repo: result.repo, env: result.env
    else
      result_logger.error 'Deployment failed', repo: result.repo, env: result.env
    end
    stream.string
  end

  def logger(stream:)
    TTY::Logger.new do |config|
      config.handlers = [:console]
      config.output = stream
    end
  end

  def status_url
    Settings.supported_envs[environment]
  end

  def prompt_user_for_branch_confirmation!
    return if tag && tag != 'main'

    prompt_text = 'You are deploying without a tag, which will deploy the default branch of all repos.  Are you sure?'
    confirmation = TTY::Prompt.new.yes?(prompt_text) do |prompt|
      prompt.default(false)
    end

    abort 'Deployment to default branch aborted.' unless confirmation
  end

  def prompt_user_for_approval_confirmation!
    return if repos_requiring_confirmation.empty?

    prompt_text = "Some repos require approval before being deployed to #{environment} " \
                  "(#{repos_requiring_confirmation.join(', ')}). Has this been approved?"

    confirmation = TTY::Prompt.new.yes?(prompt_text) { |prompt| prompt.default(false) }

    abort 'Deployment not approved! Aborting.' unless confirmation
  end

  def repos_requiring_confirmation
    repos
      .select { |repo| Array(repo.confirmation_required_envs).include?(environment) }
      .map(&:name)
  end

  def repos_missing_tag
    @repos_missing_tag ||= repos.reject do |repo|
      Dir.chdir(RepoUpdater.new(repo:).repo_dir) { system("git show-ref -q #{tag}") }
    end.map(&:name)
  end

  def auditor
    @auditor ||= Auditor.new
  end

  def strategy_for(repo)
    DeploymentStrategy.for(repo:, target: tag)
  end

  def preflight_deployment_strategies!
    repos.each do |repo|
      strategy_for(repo).class.preflight!
    end
  end
end
