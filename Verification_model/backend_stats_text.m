function txt = backend_stats_text(name, res, cfg)
% BACKEND_STATS_TEXT  Human-readable statistics of one backend reference run.
%   txt = BACKEND_STATS_TEXT(name, res, cfg)

di = double(res.disp_int(:));
co = double(res.confidence(:));
vr = logical(res.valid_raw(:));
vf = logical(res.valid_filled(:));
ds = double(res.disp_sub(:));
df = double(res.disp_final(:));
N  = numel(di);
D  = cfg.D;
th = cfg.conf_thresh;
Q  = 2^cfg.sub_frac_bits;

lowConf    = co < th;
filledPix  = ~vr & vf;
unfilled   = ~vf;
sx = bitand(cfg.backend_cfg,1) ~= 0;
hf = bitand(cfg.backend_cfg,2) ~= 0;
md = bitand(cfg.backend_cfg,4) ~= 0;
fm = bitand(cfg.backend_cfg,8) ~= 0;
fp = 2;
if isfield(cfg,'fill_passes') && ~isempty(cfg.fill_passes), fp = cfg.fill_passes; end
if isfield(res,'cfg') && isfield(res.cfg,'fill_passes') && ~isempty(res.cfg.fill_passes)
    fp = res.cfg.fill_passes;
end

lines = {};
lines{end+1} = sprintf('dataset=%s', name);
lines{end+1} = sprintf('size=%dx%d pixels=%d disparity_levels=%d', ...
    size(res.disp_int,2), size(res.disp_int,1), N, D);
lines{end+1} = sprintf(['config=CONF_THRESH=%d BACKEND_CFG=4''b%s ' ...
    '(SUBPIX=%d HOLE_FILL=%d MEDIAN=%d FILL_MODE=%d) FILL_MAX_DIST=%d SUB_FRAC_BITS=%d FILL_PASSES=%d'], ...
    th, dec2bin(cfg.backend_cfg,4), sx, hf, md, fm, ...
    cfg.fill_max_dist, cfg.sub_frac_bits, fp);
lines{end+1} = sprintf('disp_int: min=%d max=%d mean=%.4f nonzero=%d', ...
    min(di), max(di), mean(di), sum(di ~= 0));
histLine = sprintf('disp_int_hist:');
for d = 0:D-1
    histLine = [histLine sprintf(' d%d=%d', d, sum(di == d))]; %#ok<AGROW>
end
lines{end+1} = histLine;
lines{end+1} = sprintf('confidence: min=%d max=%d mean=%.4f', ...
    min(co), max(co), mean(co));
lines{end+1} = sprintf('low_confidence (<%d): count=%d ratio=%.4f%%', ...
    th, sum(lowConf), 100*sum(lowConf)/N);
lines{end+1} = sprintf('valid_raw: count=%d ratio=%.4f%%', ...
    sum(vr), 100*sum(vr)/N);
lines{end+1} = sprintf('valid_filled: count=%d ratio=%.4f%%', ...
    sum(vf), 100*sum(vf)/N);
lines{end+1} = sprintf('filled_pixels (raw invalid -> filled valid): count=%d ratio=%.4f%%', ...
    sum(filledPix), 100*sum(filledPix)/N);
if hf && isfield(res,'valid_after_passes')
    vap = logical(res.valid_after_passes(:));
    by3x3 = ~vr & vap;
    byRow = ~vap & vf;
    lines{end+1} = sprintf('valid_after_3x3_passes: count=%d ratio=%.4f%%', ...
        sum(vap), 100*sum(vap)/N);
    lines{end+1} = sprintf('filled_by_3x3_passes: count=%d ratio=%.4f%%', ...
        sum(by3x3), 100*sum(by3x3)/N);
    lines{end+1} = sprintf('residual_invalid_after_3x3_passes: count=%d ratio=%.4f%%', ...
        sum(~vap), 100*sum(~vap)/N);
    lines{end+1} = sprintf('filled_by_row_fallback: count=%d ratio=%.4f%%', ...
        sum(byRow), 100*sum(byRow)/N);
end
lines{end+1} = sprintf('unfilled_invalid (valid_filled=0): count=%d ratio=%.4f%%', ...
    sum(unfilled), 100*sum(unfilled)/N);
lines{end+1} = sprintf('disp_sub (Q12.4): min=%d max=%d mean_int=%.4f mean_px=%.4f', ...
    min(ds), max(ds), mean(ds), mean(ds)/Q);
lines{end+1} = sprintf('disp_final (Q12.4): min=%d max=%d mean_int=%.4f mean_px=%.4f', ...
    min(df), max(df), mean(df), mean(df)/Q);
if any(filledPix)
    lines{end+1} = sprintf('filled_pixels disp_final mean_px=%.4f', ...
        mean(df(filledPix))/Q);
end
txt = sprintf('%s\n', lines{:});
end
