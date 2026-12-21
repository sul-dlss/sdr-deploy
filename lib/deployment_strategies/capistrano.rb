# frozen_string_literal: true

module DeploymentStrategies
  # Executes the established Capistrano deployment workflow.
  class Capistrano < DeploymentStrategy
    def deploy(environment:, before_command: nil, command_log: nil)
      status, output = run_before_command(environment, before_command, command_log)
      return [false, output] unless status

      deploy_status, deploy_output = deploy_command(environment, command_log)
      [deploy_status, output + deploy_output]
    rescue StandardError => e
      command_log&.record_error(e)
      [false, "#{e.class}: #{e.message}\n"]
    end

    def check_ssh(environment:)
      capture_command('bundle', 'exec', 'cap', environment, 'ssh_check')
    end

    private

    def deploy_command(environment, command_log)
      set_deploy_target!
      capture_command(
        'bundle', 'exec', 'cap', environment, 'deploy',
        command_env: { 'SKIP_BUNDLE_AUDIT' => 'true' }, command_log:
      )
    end

    def run_before_command(environment, before_command, command_log)
      return [true, ''] unless before_command

      capture_command('bundle', 'exec', 'cap', environment, "remote_execute[#{before_command}]", command_log:)
    end

    def set_deploy_target!
      if target
        TTY::File.replace_in_file(
          'config/deploy.rb', /^ask :branch.+$/, "set :branch, '#{target}'", verbose: false
        )
      else
        TTY::File.replace_in_file('config/deploy.rb', /ask :branch/, 'set :branch', verbose: false)
      end
    end
  end
end
