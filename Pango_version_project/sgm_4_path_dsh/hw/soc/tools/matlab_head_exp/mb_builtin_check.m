function mb_builtin_check()
thisDir=fileparts(mfilename('fullpath')); addpath(thisDir);
root=fullfile(getenv('TEMP'),'middlebury2014'); scenes={'Adirondack','Motorcycle','Piano','Playroom'};
for si=1:numel(scenes)
 d=fullfile(root,scenes{si}); im0=imread(fullfile(d,'im0.png')); im1=imread(fullfile(d,'im1.png'));
 g0=rgb2gray(im0); g1=rgb2gray(im1); L=imresize(g0,[480 640],'bilinear'); R=imresize(g1,[480 640],'bilinear');
 gt=readPFM(fullfile(d,'disp0.pfm'),true); W0=size(gt,2); gt(~isfinite(gt))=0; gt=imresize(gt,[480 640],'bilinear')*(640/W0);
 mask=imresize(imread(fullfile(d,'disp0-n.pgm')),[480 640],'nearest')>0; valid=mask & isfinite(gt) & gt>=0 & gt<=63;
 G=im2double(L); Gs=imgaussfilt(G,2); G2=imgaussfilt(G.^2,2); S=sqrt(max(G2-Gs.^2,0)); WT30=valid&(S<=quantile(S(valid),0.30));
 for uniq=[0 5 15]
  dS=double(disparitySGM(L,R,'DisparityRange',[0 64],'UniquenessThreshold',uniq)); ok=~isnan(dS)&valid; err=abs(dS-gt); mw=ok&WT30;
  fprintf('BUILTIN %-9s uniq=%2d cov=%.1f%% ALLbad1=%.1f%% ALLbad2=%.1f%% ALL_MAE=%.2f WTcov=%.1f%% WTbad1=%.1f%% WT_MAE=%.2f\n',scenes{si},uniq,100*mean(ok(valid)),100*mean(err(ok)>1),100*mean(err(ok)>2),mean(err(ok)),100*mean(ok(WT30)),100*mean(err(mw)>1),mean(err(mw)));
 end
end
end