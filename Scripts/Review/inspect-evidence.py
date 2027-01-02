"""Read-only verification of the downloaded XCTest PNGs, without altering them."""
import sys
from pathlib import Path
from PIL import Image
from hashlib import sha256
import math
import json
from itertools import combinations

root=Path(sys.argv[1])
assert root.is_dir()
all_sha=set()
records={}
for file in sorted([*root.glob("[0-9][0-9]-*.png"),*root.glob("original-[0-9][0-9]-*.png")]):
    short_name=file.name.removeprefix('original-')
    digest=sha256(file.read_bytes()).hexdigest()
    if digest in all_sha: print('Identical screenshot:',file.name)
    all_sha.add(digest)
    with Image.open(file) as img:
        assert img.format=="PNG"
        img.verify()
    with Image.open(file) as img:
        w,h=img.size
        print(file.name,w,h,digest[:15])
        if short_name == "40-portrait-light.png":
            assert (w, h) == (1584, 690)
        else:
            assert w>=600 and h>=700
        assert img.mode in ("RGBA","RGB")
        assert max(b-a for a,b in img.getextrema()[:3])>=100
        records[file.name]={'width':w,'height':h,'sha256':digest}
        if not short_name.startswith(("05","06","07")): continue
        pixels=img.load()
        count=9 if short_name.startswith("05-") else 4
        cols=3 if count==9 else 2
        # Match the points in FilmContactSheetTests, ignoring headers/labels.
        assert w==24+cols*(432+24) and h==94+math.ceil(count/cols)*(288+78)
        vectors=[]
        for i in range(count):
            left=24+(i%cols)*456
            top=94+(i//cols)*366
            values=[pixels[x,y][:3] for x in range(left+1,left+432,3) for y in range(top+1,top+288,3)]
            vectors.append(values)
        def mad(a,b):
            return sum(abs(c-d) for u,v in zip(a,b) for c,d in zip(u,v))/(3*len(a))
        gap,a,b=min((mad(vectors[i],vectors[j]),i,j) for i,j in combinations(range(count),2))
        print('Mean absolute channel difference of closest image pair:',round(gap,4),'indices',a+1,b+1)
        if count==9:
            assert gap>0.01
            mono=max(max(pix)-min(pix) for pix in vectors[7])
            print('HP5 maximum channel difference:',mono)
            records[file.name]['hp5_max_rgb_difference']=mono
            assert mono<=3, "Visible colour cast on the monochrome preset"
        elif short_name.startswith("06-"): assert gap>0.01
        records[file.name]['closest_pair_mad']=round(gap,3)
if "16-portrait-print.png" in records:
    import numpy as np
    def rgb(path):
        with Image.open(path) as data:
            return np.asarray(data.convert("RGB"),dtype=np.int16)
    def measurements(a,b):
        d=np.abs(a-b)
        return {"mean_channel_difference":round(float(d.mean()),4),
                "fraction_modified_over_2":round(float((d.max(axis=2)>2).mean()),5)}
    if "40-portrait-light.png" in records:
        sheet = rgb(root/"40-portrait-light.png")
        # The center and right prints share identical film parameters and
        # metering. Only the optional face chroma blend differs.
        raw = sheet[90:594,24:528]
        base = sheet[90:594,540:1044]
        protected = sheet[90:594,1056:1560]
        face = np.s_[76:165,180:267]
        diff = measurements(base[face], protected[face])
        outside = measurements(base[290:], protected[290:])
        # A visible change alone cannot establish that the protection moved
        # colour *towards* the input. Compare channel separations after
        # linearising sRGB. Equal additions to R/G/B cancel by construction.
        def chroma(image):
            value = image[face].astype(np.float64) / 255.0
            linear = np.where(value <= 0.04045, value / 12.92, ((value + 0.055) / 1.055)**2.4)
            return linear[:, :, (0, 2)] - linear[:, :, 1:2]
        original = chroma(raw)
        def distance(image):
            return round(float(np.abs(chroma(image) - original).mean()), 7)
        diff["chromaBefore"] = distance(base)
        diff["chromaAfter"] = distance(protected)
        print("Portrait chroma inside face and outside mask",diff,outside)
        assert diff["mean_channel_difference"] > 0.12, diff
        assert diff["chromaAfter"] < diff["chromaBefore"], diff
        assert outside["mean_channel_difference"] < 0.05, outside
        records["40-portrait-light.png"].update(face=diff, background=outside)
        best = rgb(root/"38-burst-choice.png")
        alternate = rgb(root/"39-burst-alternate.png")
        assert best.shape == alternate.shape
        h,w = best.shape[:2]
        # Inspect the image, away from button selection indicators and text.
        region = np.s_[int(.23*h):int(.36*h),int(.38*w):int(.62*w)]
        change = measurements(best[region], alternate[region])
        print("Switching burst original changes preview",change)
        assert change["mean_channel_difference"]>10 and change["fraction_modified_over_2"]>0.40, change
        records["39-burst-alternate.png"].update(preview=change)
    if "30-portrait-styles.png" in records:
        sheet = rgb(root/"30-portrait-styles.png")
        assert sheet.shape == (990,1230,3)
        crops = []
        for i in range(6):
            x,y = 24 + (i%3)*402, 94 + (i//3)*448
            crops.append(sheet[y+2:y+376,x+2:x+376])
        comparisons = [measurements(a,b) for a,b in combinations(crops,2)]
        closest = min(row["mean_channel_difference"] for row in comparisons)
        assert closest > 1 and min(row["fraction_modified_over_2"] for row in comparisons) > 0.2, comparisons
        values = [row["mean_channel_difference"] for row in comparisons[:5]]
        # These rectangles belong only to the fixed public 512px test photo.
        # Check visible tonal detail in the same facial area for every look.
        # They are never used by the camera or its Vision implementation.
        areas = []
        for patch in crops:
            face = patch[60:120,137:191]
            eyes = patch[65:79,138:187].astype(float) @ np.array([0.2126,0.7152,0.0722])
            near_white = float((face >= 250).all(axis=2).mean())
            near_black = float((face <= 5).all(axis=2).mean())
            span = float(np.percentile(eyes,95)-np.percentile(eyes,5))
            assert near_white < 0.08 and near_black < 0.08 and span > 50, (near_white,near_black,span)
            areas.append(dict(nearWhite=round(near_white,6),nearBlack=round(near_black,6),
                              eyeRange=round(span,2),meanRGB=[round(v,2) for v in face.mean(axis=(0,1)).tolist()]))
        records["30-portrait-styles.png"].update(closest=closest,versusClassic=values,faceAreas=areas)
        print("Six style comparison, closest pair and five differences from classic",closest,values)
    if "35-portrait-crop.png" in records:
        # The same square portrait is opened in three independent UI tests.
        # Look at the rendered image, not the menu label or accessibility value.
        # Detect its horizontal extent against the dark studio background.
        spans = {}
        regions = {}
        for key in ["09-portrait.png","33-style-graded.png","35-portrait-crop.png"]:
            shot = rgb(root/key)
            h,w = shot.shape[:2]
            strip = shot[int(h*0.23):int(h*0.38)]
            visible = (np.abs(strip-np.array([16,16,19],dtype=np.int16)).max(axis=2)>18).mean(axis=0)
            edges = np.flatnonzero(visible>0.20)
            assert len(edges) and edges[0]>0.08*w and edges[-1]<0.92*w, key
            assert abs((edges[0]+edges[-1])/2 - w/2)<w*0.02, key
            spans[key] = int(edges[-1]-edges[0]+1)
            regions[key] = strip[:,int(w*0.32):int(w*0.68)].copy()
        base_span=spans["09-portrait.png"]
        assert base_span>0.5*w and abs(spans["33-style-graded.png"]-base_span)<0.02*w,spans
        ratio=spans["35-portrait-crop.png"]/base_span
        assert 0.73<ratio<0.77, spans
        colour=measurements(regions["09-portrait.png"],regions["33-style-graded.png"])
        assert colour["mean_channel_difference"]>1 and colour["fraction_modified_over_2"]>0.20,colour
        records["33-style-graded.png"].update(preview=colour)
        records["35-portrait-crop.png"].update(originalWidth=base_span,croppedWidth=spans["35-portrait-crop.png"],
                                               widthRatio=round(ratio,5))
        print("Studio grade and square-to-portrait width",colour,spans)
    proof=rgb(root/"16-portrait-print.png")
    assert proof.shape==(704,1096,3)
    original=proof[96:608,24:536]
    graded=proof[96:608,560:1072]
    portrait_file=Path("UITests")/"portrait.png"
    source=measurements(original,rgb(portrait_file))
    assert source['mean_channel_difference'] < 0.5
    grade=measurements(original,graded)
    assert grade['mean_channel_difference']>1 and grade['fraction_modified_over_2']>0.2
    records['16-portrait-print.png'].update(source=source, grade=grade)
    print("Unchanged original and graded portrait",source,grade)
    positions=[]
    for key in ['12-portrait-guide.png','14-portrait-close.png','15-portrait-full.png']:
        # Inspect only the viewfinder. The bottom controls contain coloured
        # photographer icons and cannot be used to prove a ring is visible.
        frame=rgb(root/key)
        h,w=frame.shape[:2]
        roi=frame[int(h*.185):int(h*.637),int(w*.20):int(w*.77)]
        def locate(colour):
            py,px=np.nonzero(np.abs(roi-np.array(colour)).max(axis=2)<16)
            return dict(pixels=int(len(py)),y=round(float(py.mean()),2) if len(py) else None)
        dot=locate([251,191,36])
        arc=locate([255,45,85])
        assert dot['pixels'] > 200 and arc['pixels'] > 24,(key,dot,arc)
        positions.append(arc['y'])
        records[key].update(subjectMarker=dot,targetArc=arc)
    assert positions[1] > positions[0] + 40 and positions[0] > positions[2] + 40,positions
    print('Distinct portrait targets for half, close and cropped full body',positions)
    if {'01-analysis.png','02-recommended-film.png'} <= records.keys():
        a,b=[rgb(root/name) for name in ['01-analysis.png','02-recommended-film.png']]
        h,w=a.shape[:2]
        assert a.shape==b.shape
        region=np.s_[int(.21*h):int(.41*h),int(.21*w):int(.79*w)]
        applied=measurements(a[region],b[region])
        assert applied['mean_channel_difference']>1 and applied['fraction_modified_over_2']>0.2
        print("Visual change in central preview after recommendation",applied)
        records['02-recommended-film.png'].update(preview=applied)
if len(sys.argv)>2:
    Path(sys.argv[2]).write_text(json.dumps(records,indent=2),encoding="utf8")
assert records, "no named PNGs"
