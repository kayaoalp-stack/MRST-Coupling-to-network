function R = run_comparison(set_file, n_max)
% RUN_COMPARISON  Recompute the code side of the PIPESIM comparison.
%   R = run_comparison('setB_operating_range.csv')      all 693 cases of Set B
%   R = run_comparison('setA_wide_range.csv', 20)       first 20 cases of Set A
% For each case, the inlet pressure is computed with trunkline_inlet_pressure
% (isothermal 10 C, as in the comparison) and compared with the stored code
% value and the PIPESIM value. The result is written to recomputed_<set file>.
% About 1-3 s per case.
if nargin < 1 || isempty(set_file), set_file = 'setB_operating_range.csv'; end
if nargin < 2 || isempty(n_max), n_max = Inf; end
fid = fopen(set_file);  fgetl(fid);
C = textscan(fid, '%f %f %f %f %f %f %f %s %*[^\n]', 'Delimiter', ',', 'EmptyValue', NaN);
fclose(fid);
n = min(numel(C{1}), n_max);
R = zeros(n, 5);
fprintf('%6s %4s %6s %6s %6s | %10s %10s %10s\n', 'Case', 'D', 'Q', 'WGR', 'Pout', 'PIPESIM', 'stored', 'now');
for k = 1:n
    Pin = trunkline_inlet_pressure(C{5}(k), C{3}(k), C{4}(k), C{2}(k), true);
    R(k,:) = [C{1}(k), C{6}(k), C{7}(k), Pin, Pin - C{7}(k)];
    fprintf('%6d %4g %6g %6g %6g | %10.3f %10.3f %10.3f\n', C{1}(k), C{2}(k), C{3}(k), C{4}(k), C{5}(k), C{6}(k), C{7}(k), Pin);
end
out = ['recomputed_' set_file];
fid = fopen(out, 'w');
fprintf(fid, 'Case,Pin_PIPESIM_bar,Pin_code_stored_bar,Pin_code_now_bar,difference_bar\n');
fprintf(fid, '%d,%.4f,%.4f,%.4f,%.4f\n', R');
fclose(fid);
fprintf('Written %s. Largest |now - stored| = %.4f bar\n', out, max(abs(R(:,5))));
end
