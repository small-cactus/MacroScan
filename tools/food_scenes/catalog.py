"""Recipe and vessel compatibility, shared without importing Blender."""
FAMILIES={
    'berries': ('bowl',),
    'salmon': ('plate','bowl'),
    'snack': ('plate','board'),
    'caprese': ('plate','board'),
    'mediterranean': ('plate',),
    'beans': ('plate',),
    'pancakes': ('plate',),
    'supper': ('plate',),
    'grill': ('plate',),
    'toast': ('plate','board'),
    'burger': ('plate','board'),
    'pizza': ('plate','board'),
    'pasta': ('plate','bowl','skillet'),
    'salad': ('plate','bowl'),
}

TOAST=('egg','avocado','avocado-egg','brunch')

PANCAKES=('classic','berries','strawberry','banana','shortcake')
YOGURT=('bramble','strawberry','banana','mixed')
CAPRESE=('stacked','fan','cherry')
BURGER=('classic','cheese','double','garden')
PIZZA=('cheese','margherita','pepperoni','slice')
PASTA=('marinara','pesto','cheese','cream','ragu')
SALAD=('caesar','chicken-caesar','greek','garden','chicken')
OPTIONS={'salad':SALAD,'pasta':PASTA,'pizza':PIZZA,'burger':BURGER,'caprese':CAPRESE,'toast':TOAST,'pancakes':PANCAKES,'berries':YOGURT}

GRILL={
    'protein':('salmon','chicken','steak'),
    'starch':('mash','sweet','wedges'),
    'side':('asparagus','carrots','broccoli'),
}


def menu(options,rng):
    choices=options.split(',') if options else ['any']*len(GRILL)
    if len(choices)!=len(GRILL): raise ValueError('Specify protein,starch,side')
    selection={}
    for (role,pool),name in zip(GRILL.items(),choices):
        # Draw all roles even if overridden. Changing only the vegetable
        # from the CLI cannot silently change the main course.
        random=str(rng.choice(pool))
        if name!='any' and name not in pool:
            raise ValueError(f'Unknown {role}. Choose any or one of {pool}')
        selection[role]=random if name=='any' else name
    return selection
