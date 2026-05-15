classdef PowerQualityAppv1 < matlab.apps.AppBase

    % --- UI Component Properties ---
    properties (Access = public)
        UIFigure      matlab.ui.Figure
        MainAxes, FFTAxes
        ConnectButton, FilterButton, StatusLamp, THDLabel, VrmsLabel, WarningLabel
        NoiseSlider, SliderLabel
    end
    
    % --- System Properties ---
    properties (Access = private)
        fs = 5000                   % Sampling Frequency (Hz)
        t_step = 0                  % Continuous Time Tracker
        IsConnected = false         % System Connection State
        IsFilterOn = false          % Digital Filtering State
        TimerObj                    % Real-time Execution Timer
        WindowSize = 500            % Data Window Size for Plotting
        
        % Arduino Configuration
        a                           % Arduino Object
        BuzzerPin = 'D7'
        RelayPin = 'D8'
        RedPin = 'D10'
        YellowPin = 'D11'
        GreenPin = 'D12'
        ArduinoConnected = false    % Hardware Status Flag
    end

    methods (Access = private)
        
        % Safe Shutdown Method (Triggered by 'X' or Disconnect)
        function deleteApp(app)
            app.IsConnected = false;
            
            % Stop and Delete Timer
            if ~isempty(app.TimerObj) && isvalid(app.TimerObj)
                stop(app.TimerObj); 
                delete(app.TimerObj);
            end
            
            % Reset Hardware and Disconnect Arduino
            if app.ArduinoConnected
                try
                    % Set Relay High to Open (Active Low Logic)
                    writeDigitalPin(app.a, app.RelayPin, 1); 
                    delete(app.a);
                catch
                    % Silent catch for safe cleanup
                end
            end
            delete(app.UIFigure);
        end

        % Real-time Signal Processing and Visualization
        function UpdateSignal(app)
            % Signal Parameters
            V_peak = 220 * sqrt(2); 
            f0 = 50; 
            
            % Generate Time Vector
            app.t_step = app.t_step + (1/app.fs);
            t_vector = app.t_step : 1/app.fs : app.t_step + (app.WindowSize-1)/app.fs;
            
            % Signal Synthesis (Pure + Harmonics + Noise)
            noise_level = app.NoiseSlider.Value;
            v_pure = V_peak * sin(2*pi*f0*t_vector);
            
            % Adding 3rd and 5th Harmonics based on Slider input
            a3 = noise_level * 1.5; 
            a5 = noise_level * 0.9;
            rand_n = (rand(size(t_vector)) - 0.5) * (noise_level * 0.2);
            distorted = v_pure + a3*sin(2*pi*150*t_vector) + a5*sin(2*pi*250*t_vector) + rand_n;
            
            % Statistical Calculations (Vrms and THD)
            current_vrms = sqrt(mean(distorted.^2));
            current_thd = (sqrt(a3^2 + a5^2) / V_peak) * 100;
            
            % Update UI Labels
            app.VrmsLabel.Text = sprintf('V_rms: %.1f V', current_vrms);
            app.THDLabel.Text = sprintf('THD: %.2f %%', current_thd);
            
            % --- Time Domain Plotting ---
            cla(app.MainAxes); 
            hold(app.MainAxes, 'on'); 
            grid(app.MainAxes, 'on');
            plot(app.MainAxes, t_vector, distorted, 'r');
            title(app.MainAxes, 'Voltage Waveform (Time Domain)', 'Color', 'y', 'FontSize', 12);
            xlabel(app.MainAxes, 'Time (s)'); 
            ylabel(app.MainAxes, 'Voltage (V)');
            
            % Apply Digital Filtering if Enabled
            if app.IsFilterOn
                try
                    % 4th Order Butterworth Low-pass Filter (75Hz Cutoff)
                    [b_filt, a_filt] = butter(4, 75/(app.fs/2), 'low');
                    clean_sig = filtfilt(b_filt, a_filt, distorted);
                    plot(app.MainAxes, t_vector, clean_sig, 'g', 'LineWidth', 2);
                catch
                    % Filter Error Handling
                end
            end
            app.MainAxes.XLim = [t_vector(1) t_vector(end)];
            app.MainAxes.YLim = [-450 450];
            
            % --- Frequency Domain Plotting (FFT) ---
            cla(app.FFTAxes); 
            hold(app.FFTAxes, 'on'); 
            grid(app.FFTAxes, 'on');
            N = length(distorted); 
            Y = fft(distorted - mean(distorted));
            P2 = abs(Y/N); 
            P1 = P2(1:floor(N/2)+1); 
            f = app.fs*(0:floor(N/2))/N;
            plot(app.FFTAxes, f, P1, 'r');
            title(app.FFTAxes, 'Harmonic Spectrum (Frequency Domain)', 'Color', 'y', 'FontSize', 12);
            xlabel(app.FFTAxes, 'Frequency (Hz)'); 
            ylabel(app.FFTAxes, 'Magnitude');
            app.FFTAxes.XLim = [0 500];

            % --- Protection and Hardware Logic (Active Low Relay) ---
            if current_thd < 5
                % Healthy State
                app.StatusLamp.Color = 'green'; 
                app.WarningLabel.Text = 'Grid Status: Healthy';
                updateArduinoHardware(app, 0, 0, 1, 0, 0); % Relay 0 = Energized/Connect
            elseif current_thd < 12
                % Warning State
                app.StatusLamp.Color = 'yellow'; 
                app.WarningLabel.Text = 'Grid Status: Warning';
                updateArduinoHardware(app, 0, 1, 0, 0, 0); 
            else
                % Critical State (Protection Triggered)
                app.StatusLamp.Color = 'red'; 
                app.WarningLabel.Text = 'Grid Status: Critical';
                updateArduinoHardware(app, 1, 0, 0, 1, 1); % Relay 1 = De-energized/Disconnect
            end
        end

        % Global Hardware Update Method
        function updateArduinoHardware(app, red, yellow, green, buzzer, relay)
            if app.ArduinoConnected && ~isempty(app.a)
                try
                    writeDigitalPin(app.a, app.RedPin, red);
                    writeDigitalPin(app.a, app.YellowPin, yellow);
                    writeDigitalPin(app.a, app.GreenPin, green);
                    writeDigitalPin(app.a, app.BuzzerPin, buzzer);
                    writeDigitalPin(app.a, app.RelayPin, relay);
                catch
                    % Failed to write to pins
                end
            end
        end

        % Handle Connection Logic
        function ConnectButtonPushed(app, ~)
            if ~app.IsConnected
                % Force clear previous Arduino instances from Workspace
                evalin('base', 'clear a; if exist(''ans'',''var''), clear ans; end');
                
                app.WarningLabel.Text = 'Searching for Arduino...'; 
                drawnow;
                try
                    app.a = arduino(); 
                    app.ArduinoConnected = true;
                    app.IsConnected = true;
                    app.ConnectButton.Text = 'DISCONNECT'; 
                    app.ConnectButton.BackgroundColor = [0.8 0 0];
                    app.WarningLabel.Text = 'System Online';
                    
                    % Initialize Timer for Real-time Execution (20Hz)
                    app.TimerObj = timer('ExecutionMode', 'fixedRate', 'Period', 0.05, 'TimerFcn', @(~,~) UpdateSignal(app));
                    start(app.TimerObj);
                catch
                    % Failover to Simulation Mode if Hardware is missing
                    app.ArduinoConnected = false;
                    app.IsConnected = true; 
                    app.ConnectButton.Text = 'DISCONNECT'; 
                    app.WarningLabel.Text = 'Simulation Mode (No Arduino)';
                    app.TimerObj = timer('ExecutionMode', 'fixedRate', 'Period', 0.05, 'TimerFcn', @(~,~) UpdateSignal(app));
                    start(app.TimerObj);
                end
            else
                % Disconnect Triggered
                app.IsConnected = false;
                app.ConnectButton.Text = 'CONNECT TO GRID'; 
                app.ConnectButton.BackgroundColor = [0 0.6 0];
                
                if isvalid(app.TimerObj), stop(app.TimerObj); delete(app.TimerObj); end
                
                if app.ArduinoConnected
                    try
                        % Ensure Relay disconnects before closing port
                        updateArduinoHardware(app, 0, 0, 0, 0, 1); 
                        delete(app.a);
                    catch
                    end
                    app.ArduinoConnected = false;
                end
                app.WarningLabel.Text = 'System Ready';
            end
        end

        % Toggle Digital Filtering
        function FilterButtonPushed(app, ~)
            app.IsFilterOn = ~app.IsFilterOn;
            app.FilterButton.Text = iif(app.IsFilterOn, 'FILTER: ON', 'FILTER: OFF');
            app.FilterButton.BackgroundColor = iif(app.IsFilterOn, [0 0.8 0.8], [0.5 0.5 0.5]);
        end
    end

    % --- UI Building Methods ---
    methods (Access = private)
        function createComponents(app)
            % Main UI Figure
            app.UIFigure = uifigure('Name', 'Power Quality Analyzer v3.3 Final', 'Position', [100 100 1050 650], 'Color', [0.05 0.05 0.05]);
            app.UIFigure.CloseRequestFcn = @(src, event) deleteApp(app);
            
            % Axes Initialization
            app.MainAxes = uiaxes(app.UIFigure, 'Position', [50 250 450 350], 'Color', 'k', 'XColor', 'w', 'YColor', 'w');
            app.FFTAxes = uiaxes(app.UIFigure, 'Position', [550 250 450 350], 'Color', 'k', 'XColor', 'w', 'YColor', 'w');
            
            % Control Elements
            app.ConnectButton = uibutton(app.UIFigure, 'push', 'Position', [50 80 180 50], 'Text', 'CONNECT TO GRID', 'BackgroundColor', [0 0.6 0], 'FontColor', 'w', 'ButtonPushedFcn', @(btn,e) ConnectButtonPushed(app,e));
            app.FilterButton = uibutton(app.UIFigure, 'push', 'Position', [240 80 150 50], 'Text', 'FILTER: OFF', 'BackgroundColor', [0.5 0.5 0.5], 'ButtonPushedFcn', @(btn,e) FilterButtonPushed(app,e));
            app.NoiseSlider = uislider(app.UIFigure, 'Position', [420 95 250 3], 'Limits', [0 200], 'Value', 10);
            
            % Information Labels
            app.VrmsLabel = uilabel(app.UIFigure, 'Position', [700 80 160 50], 'Text', 'V_rms: 0.0 V', 'FontColor', 'c', 'FontSize', 22);
            app.THDLabel = uilabel(app.UIFigure, 'Position', [870 80 160 50], 'Text', 'THD: 0.00 %', 'FontColor', [1 0.8 0], 'FontSize', 22);
            app.WarningLabel = uilabel(app.UIFigure, 'Position', [300 150 400 30], 'Text', 'Hardware Ready', 'FontColor', 'w', 'HorizontalAlignment', 'center');
            app.StatusLamp = uilamp(app.UIFigure, 'Position', [1000 155 25 25], 'Color', [0.3 0.3 0.3]);
        end
    end
    
    % --- Constructor ---
    methods (Access = public)
        function app = PowerQualityAppv1
            createComponents(app);
        end
    end
end

% Helper Function for Conditional Logic (Inline IF)
function res = iif(cond, valTrue, valFalse)
    if cond, res = valTrue; else, res = valFalse; end
end